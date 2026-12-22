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

AC2: a Claude Code task (a stand-in program, so Noon starts it with its hook
plugin and the agents' environment) gets its brief from `claude-event`'s
SessionStart and a note when it reads a file other tasks changed, printed
as the hook's one JSON line, and `activity.read` records each as `advice`
with its text. Real runtime, real PTY sessions, real files."""
import base64
import json
import os
import socket
import sqlite3
import subprocess
import time
import uuid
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
                # One name, the task's: its instructions' first line, quoted.
                self.assertTrue(task['name'].startswith('“') and task['name'].endswith('”'), task['name'])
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

    def stand_in_claude(self):
        """A program Noon starts as Claude Code: it answers the version probe,
        then records its arguments and environment and waits."""
        folder = self.root / 'stand-in'
        folder.mkdir(exist_ok=True)
        program = folder / 'claude'
        program.write_text('#!/bin/sh\n'
                           'if [ "$1" = "--version" ]; then echo "2.1.319 (Claude Code)"; exit 0; fi\n'
                           f'printf "%s\\n" "$@" > "{folder}/args"\n'
                           f'env > "{folder}/env.part" && /bin/mv "{folder}/env.part" "{folder}/env"\n'
                           'exec sleep 600\n')
        program.chmod(0o755)
        record = self.client.call('session.start', {
            'id': str(uuid.uuid4()), 'project_id': self.project, 'title': 'Read the shared files',
            'provider': 'Claude Code', 'program': str(program), 'args': [], 'integration': 'claude_hooks'}, timeout=60)
        self.until(lambda: (folder / 'env').exists() and (folder / 'args').exists(), 'the stand-in started', 20)
        args = (folder / 'args').read_text().splitlines()
        env = dict(line.split('=', 1) for line in (folder / 'env').read_text().splitlines() if '=' in line)
        plugin = Path(args[args.index('--plugin-dir') + 1])
        return record, plugin / 'events.sock', env

    def hook(self, record, endpoint, env, payload):
        variables = {k: v for k, v in os.environ.items() if not k.startswith('ATLAS_')}
        variables.update({k: env[k] for k in ('ATLAS_DATA_DIR', 'ATLAS_PROJECT_ID', 'ATLAS_AGENT_NOTES')})
        out = subprocess.run([str(runtime.BINARY), 'claude-event', str(endpoint), record['id'], record['workspace']],
                             input=json.dumps(dict(payload, session_id=record['id'])), capture_output=True,
                             text=True, timeout=10, env=variables)
        self.assertEqual(out.returncode, 0, out.stderr)
        return out.stdout

    def test_a_message_between_agents_is_recorded_for_both_tasks(self):
        """MG10: Claude Code hands an agent another session's message as a prompt whose
        tag names the sender's process; Noon records which task's terminal that process
        runs in, and never the text."""
        a, b = self.start_shell(), self.start_shell()
        record, endpoint, env = self.stand_in_claude()
        pids = {}
        for task in (a, b):
            # The agent itself, or anything it started in its terminal.
            pid_file = self.root / f"pid-{task['id']}"
            self.client.call('session.input', {'id': task['id'], 'data': base64.b64encode(
                f'sh -c \'echo $$ > "{pid_file}"; exec sleep 300\' &\n'.encode()).decode()})
            self.until(lambda: pid_file.exists() and pid_file.read_text().strip(), 'the process', 10)
            pids[task['id']] = int(pid_file.read_text())
        def message(source):
            self.hook(record, endpoint, env, {'hook_event_name': 'UserPromptSubmit', 'cwd': record['workspace'],
                                              'prompt': f'<cross-session-message from="uds:/tmp/cc-socks/{source}.sock" '
                                                        'from-name="x" from-mode="auto">\nthe-secret-words\n</cross-session-message>'})
        def messages():
            return [(m['from'], m['to'], m['count']) for m in self.client.call('snapshot')['messages']]
        self.assertEqual(messages(), [])
        # Not a task's process, and no process at all: no record.
        message(os.getpid())
        message(999999)
        message(pids[a['id']])
        self.until(lambda: messages() == [(a['id'], record['id'], 1)], "A's message", 10)
        message(pids[b['id']])
        message(pids[a['id']])
        self.until(lambda: messages() == [(a['id'], record['id'], 2), (b['id'], record['id'], 1)], 'both senders', 10)
        # A subagent's hook, and a prompt that only quotes the tag, are none.
        self.hook(record, endpoint, env, {'hook_event_name': 'UserPromptSubmit', 'agent_id': 'x', 'cwd': record['workspace'],
                                          'prompt': f'<cross-session-message from="uds:/s/{pids[a["id"]]}.sock">'})
        self.hook(record, endpoint, env, {'hook_event_name': 'UserPromptSubmit', 'cwd': record['workspace'],
                                          'prompt': f'see <cross-session-message from="uds:/s/{pids[a["id"]]}.sock">'})
        time.sleep(1)
        self.assertEqual([m[2] for m in messages()], [2, 1])
        self.client.close()
        for path in self.directory.rglob('*'):
            if path.is_file():
                self.assertNotIn(b'the-secret-words', path.read_bytes(), path)

    def test_an_overloaded_computer_is_said_while_a_task_runs(self):
        """MG11: read only while a task runs, shown once it holds, in the snapshot and
        in noon_status (its own look)."""
        self.client.close()
        load = self.root / 'load'
        load.write_text('99 18')
        os.environ['ATLAS_TEST_LOAD_FILE'] = str(load)
        self.addCleanup(os.environ.pop, 'ATLAS_TEST_LOAD_FILE')
        self.client = runtime.Client(self.directory)
        def shown():
            return self.client.call('snapshot')['machine_load']
        time.sleep(1)
        self.assertIsNone(shown(), 'no task runs')
        task = self.start_shell()
        self.until(lambda: shown() == {'load': 99.0, 'cores': 18}, 'the load', 10)
        def status():
            asked = json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call',
                                'params': {'name': 'noon_status', 'arguments': {}}}) + '\n'
            out = subprocess.run([str(runtime.BINARY), 'mcp', '--data-dir', str(self.directory), '--project',
                                  self.project, '--session', task['id']], input=asked, capture_output=True,
                                 text=True, timeout=30)
            return json.loads(out.stdout)['result']['content'][0]['text']
        self.assertIn('This computer is overloaded: load 99 on 18 cores; tests with time limits may fail.', status())
        load.write_text('20 18')
        self.until(lambda: shown() is None, 'the load gone', 10)
        self.assertNotIn('overloaded', status())
        load.write_text('99 18')
        self.until(lambda: shown(), 'the load again', 10)
        self.client.call('session.stop', {'id': task['id']})
        self.until(lambda: shown() is None, 'no task runs', 20)

    def test_hooks_tell_the_agent_and_the_journal_records_it(self):
        a, b, c = self.three_tasks()
        record, endpoint, env = self.stand_in_claude()
        self.assertEqual((env['ATLAS_DATA_DIR'], env['ATLAS_PROJECT_ID'], env['ATLAS_AGENT_NOTES']),
                         (str(self.directory), self.project, '1'))
        workspace = Path(record['workspace']).resolve()
        brief = self.hook(record, endpoint, env, {'hook_event_name': 'SessionStart', 'source': 'startup',
                                                  'cwd': str(workspace)})
        self.assertEqual(brief.count('\n'), 1, brief)
        told = json.loads(brief)['hookSpecificOutput']
        self.assertEqual(told['hookEventName'], 'SessionStart')
        self.assertTrue(told['additionalContext'].startswith('Noon: 3 other tasks run on this project.'), told)
        # Reading b.js, which A and B changed: a note naming both; reading it
        # again at once: nothing.
        read = {'hook_event_name': 'PostToolUse', 'tool_name': 'Read', 'tool_use_id': 'toolu_1',
                'tool_input': {'file_path': str(workspace / 'src/b.js')}, 'tool_response': {'type': 'text'},
                'cwd': str(workspace)}
        note = json.loads(self.hook(record, endpoint, env, read))['hookSpecificOutput']['additionalContext']
        self.assertTrue(note.startswith('Noon: “'), note)
        self.assertIn(' changed src/b.js', note)
        self.assertEqual(self.hook(record, endpoint, env, dict(read, tool_use_id='toolu_2')), '')
        # A file no one else changed, or outside the workspace: nothing.
        self.assertEqual(self.hook(record, endpoint, env, dict(read, tool_use_id='toolu_3',
                                                               tool_input={'file_path': str(workspace / 'README.md')})), '')
        self.assertEqual(self.hook(record, endpoint, env, dict(read, tool_use_id='toolu_4',
                                                               tool_input={'file_path': '/etc/hosts'})), '')
        # MG6: before a script that names a contested file runs, whatever writes it: a
        # note that the command names it. One that only reads says nothing yet.
        script = "python3 - <<'E'\nopen('src/app.js', 'w').write('x')\nE\n"
        ask = {'hook_event_name': 'PreToolUse', 'tool_name': 'Bash', 'tool_use_id': 'toolu_7', 'cwd': str(workspace)}
        path = 'src/app.js'
        self.assertEqual(self.hook(record, endpoint, env, dict(ask, tool_input={'command': f'cat {path}'})), '')
        named = json.loads(self.hook(record, endpoint, env, dict(ask, tool_input={'command': script})))
        named = named['hookSpecificOutput']['additionalContext']
        self.assertTrue(named.startswith(f'Noon: your command names {path}, which “'), named)
        self.assertEqual(self.hook(record, endpoint, env, dict(ask, tool_input={'command': script})), '')
        # The journal records what was told, with its text.
        def advice():
            return [e for e in self.client.call('activity.read', {'limit': 128})['events']
                    if e.get('session_id') == record['id'] and e['kind'] == 'advice']
        self.until(lambda: len(advice()) == 3, 'the advice records', 10)
        brief_record, note_record, named_record = advice()
        self.assertEqual((named_record['value'], named_record['text']), ('note', named))
        # Naming a file isn't editing it: nothing else is recorded for it.
        self.assertFalse([e for e in self.client.call('activity.read', {'limit': 128})['events']
                          if e.get('session_id') == record['id'] and e['kind'] in ('read', 'edit')
                          and base64.b64decode(e.get('file_id') or '').decode() == path])
        self.assertEqual((brief_record['source'], brief_record['value'], brief_record['text']),
                         ('claude_hooks', 'brief', told['additionalContext']))
        self.assertEqual((note_record['value'], note_record['text'], base64.b64decode(note_record['file_id']).decode()),
                         ('note', note, 'src/b.js'))
        # N10: a Read and an Edit in another checkout of this repository (B's
        # workspace) are counted as work outside the workspace; XP4: naming the
        # file and its place (this project, another checkout); /etc/hosts isn't.
        elsewhere = Path(b['workspace']).resolve() / 'src/b.js'
        self.hook(record, endpoint, env, dict(read, tool_use_id='toolu_5', tool_input={'file_path': str(elsewhere)}))
        self.hook(record, endpoint, env, {'hook_event_name': 'PostToolUse', 'tool_name': 'Edit',
                                          'tool_use_id': 'toolu_6', 'tool_input': {'file_path': str(elsewhere)},
                                          'tool_response': {'success': True}, 'cwd': str(workspace)})
        def outside():
            return self.client.call('snapshot').get('outside', {}).get(record['id'])
        self.until(lambda: outside() and outside()['edits'] == 1, 'the work outside', 10)
        self.assertEqual((outside()['reads'], outside()['searches'], outside()['edits']), (1, 0, 1))
        records = [e for e in self.client.call('activity.read', {'limit': 128})['events']
                   if e.get('session_id') == record['id'] and e['kind'] == 'outside']
        self.assertEqual([(e['value'], base64.b64decode(e['file_id']).decode(), e['place']) for e in records],
                         [(kind, 'src/b.js', {'project': self.project, 'checkout': 'other'}) for kind in ('read', 'edit')])
        # Notes off: nothing printed, nothing recorded.
        self.assertEqual(self.hook(record, endpoint, dict(env, ATLAS_AGENT_NOTES='0'),
                                   {'hook_event_name': 'SessionStart', 'source': 'startup', 'cwd': str(workspace)}), '')
        self.client.call('session.stop', {'id': record['id']})

    def test_a_read_that_doesn_t_return_never_holds_the_agent(self):
        """The agents stop a hook after 2 s and say so in the user's terminal. A
        stalled look for something to say (`answer`) or a stall before the events
        (`events`) ends the hook in time, silently; what wasn't said is said by
        the next hook, and the work left behind never reports an event late."""
        a, b, c = self.three_tasks()
        # A forecast that settles between two hooks would be news to the second.
        self.until(lambda: (self.coordination().get('forecast') or {}).get('stale') is False and
                   all((p.get('forecast') or {}).get('result') not in (None, 'pending')
                       for p in self.coordination()['pairs']), 'the forecasts', 90)
        workspace = str(Path(a['workspace']).resolve())
        payload = {'hook_event_name': 'UserPromptSubmit', 'cwd': workspace, 'prompt': 'go', 'turn_id': 'turn'}
        base = {k: v for k, v in os.environ.items() if not k.startswith('ATLAS_')}
        base.update(ATLAS_DATA_DIR=str(self.directory), ATLAS_PROJECT_ID=self.project, ATLAS_AGENT_NOTES='1')
        listeners = {}
        for command, name in [('claude-event', 'c'), ('codex-event', 'x')]:
            with self.subTest(command=command):
                folder = self.root/name
                folder.mkdir()
                listener = listeners[command] = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
                self.addCleanup(listener.close)
                listener.bind(str(folder/'events.sock'))
                listener.settimeout(.2)

                def received():
                    kinds = []
                    try:
                        while True:
                            kinds.append(json.loads(listener.recv(4096))['event'])
                    except socket.timeout:
                        return kinds

                def hook(stall=None):
                    env = dict(base, ATLAS_TEST_HOOK_STALL=stall) if stall else base
                    began = time.monotonic()
                    # `run` returns once nothing holds the hook's output, as the agents do.
                    out = subprocess.run([str(runtime.BINARY), command, str(folder/'events.sock'), a['id'], workspace],
                                         input=json.dumps(dict(payload, session_id=a['id'])), capture_output=True,
                                         text=True, timeout=10, env=env)
                    self.assertEqual((out.returncode, out.stderr), (0, ''))
                    return out.stdout, time.monotonic() - began

                said, took = hook('answer')
                self.assertEqual((said, received()), ('', ['UserPromptSubmit']))
                self.assertLess(took, 2)
                self.assertFalse((folder/'told.json').exists())
                said, _ = hook()
                self.assertIn('Noon: ', json.loads(said)['hookSpecificOutput']['additionalContext'])
                self.assertEqual(received(), ['UserPromptSubmit', 'advice'])
                self.assertEqual(hook()[0], '')
                self.assertEqual(received(), ['UserPromptSubmit'])
                said, took = hook('events')
                # The stall is 4 s; the limit 1.5 s.
                self.assertEqual(said, '')
                self.assertLess(took, 3)
        time.sleep(4)
        for listener in listeners.values():
            with self.assertRaises(socket.timeout):
                listener.recv(4096)

    def test_a_task_of_another_project_is_refused(self):
        a = self.start_shell()
        out = subprocess.run([str(runtime.BINARY), 'facts', '--data-dir', str(self.directory), '--project',
                              'not-this-project', '--session', a['id'], 'others'],
                             capture_output=True, text=True, timeout=30)
        self.assertNotEqual(out.returncode, 0)
        self.assertIn('no task', out.stderr)


if __name__ == '__main__':
    unittest.main()
