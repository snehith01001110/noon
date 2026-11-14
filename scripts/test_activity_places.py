#!/usr/bin/env python3
"""XP4: a read, search or edit of a file in another imported project is
recorded with that project and which checkout holds it, for Claude Code's file
tools, both agents' plainly written shell reads and writes, and Codex's
patches; the task's last touch carries the place; the snapshot sends it.

Real runtime and hook commands (`claude-event`, `codex-event`), stand-in agents
driven by the hook payloads the agents send (as XP0 measured them), disposable
repositories and private app data."""
import base64
import json
import os
from pathlib import Path
import statistics
import subprocess
import time
import unittest
import uuid

import test_runtime as runtime
import test_codex_activity as codex


def file_id(path):
    return base64.b64encode(os.fsencode(path)).decode()


class ActivityPlacesTests(unittest.TestCase):
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    launch = runtime.RuntimeTests.launch
    fake_provider = codex.CodexActivityTests.fake_provider
    start_codex = codex.CodexActivityTests.start_codex
    wait_agent = codex.CodexActivityTests.wait_agent
    emit = codex.CodexActivityTests.emit
    events = codex.CodexActivityTests.events

    def setUp(self):
        runtime.RuntimeTests.setUp(self)
        # A (the task's project) is `self.repo`; B is imported with a second
        # worktree; C is a repository Noon doesn't hold; `loose` holds no Git.
        self.a = self.repo
        self.b = self.root / 'backend'
        self.c = self.root / 'unimported'
        for repo in (self.b, self.c):
            repo.mkdir()
            self.run_git(repo, 'init', '-q', '-b', 'main')
            (repo / 'src').mkdir()
            (repo / 'src/api.ts').write_text('export const api = 1\n')
            self.run_git(repo, 'add', '.')
            self.run_git(repo, 'commit', '-qm', 'fixture')
        self.b_tree = self.root / 'backend-tree'
        self.run_git(self.b, 'worktree', 'add', '-q', '-b', 'other', str(self.b_tree))
        self.loose = self.root / 'loose'
        self.loose.mkdir()
        (self.loose / 'notes.txt').write_text('loose\n')
        self.project_b = self.client.call('project.add', {'path': str(self.b)})['id']

    def run_git(self, repo, *args):
        subprocess.check_output(['/usr/bin/git', '-C', str(repo), '-c', 'user.email=t@example.invalid',
                                 '-c', 'user.name=t', *args], stderr=subprocess.STDOUT)

    def until(self, condition, what, seconds=10):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if condition():
                return
            time.sleep(.05)
        self.fail('timed out waiting for ' + what)

    def stand_in_claude(self):
        """A program Noon starts as Claude Code (AC2's harness): it answers the
        version probe, records its arguments and environment, and waits."""
        folder = self.root / 'stand-in'
        folder.mkdir(exist_ok=True)
        program = folder / 'claude'
        program.write_text('#!/bin/sh\n'
                           'if [ "$1" = "--version" ]; then echo "2.1.325 (Claude Code)"; exit 0; fi\n'
                           f'printf "%s\\n" "$@" > "{folder}/args"\n'
                           f'env > "{folder}/env.part" && /bin/mv "{folder}/env.part" "{folder}/env"\n'
                           'exec sleep 600\n')
        program.chmod(0o755)
        record = self.client.call('session.start', {
            'id': str(uuid.uuid4()), 'project_id': self.project, 'title': 'Work across projects',
            'provider': 'Claude Code', 'program': str(program), 'args': [], 'integration': 'claude_hooks'}, timeout=60)
        self.until(lambda: (folder / 'env').exists() and (folder / 'args').exists(), 'the stand-in started', 20)
        args = (folder / 'args').read_text().splitlines()
        env = dict(line.split('=', 1) for line in (folder / 'env').read_text().splitlines() if '=' in line)
        endpoint = Path(args[args.index('--plugin-dir') + 1]) / 'events.sock'
        self.wait_state(record['id'], {'running'})
        return record, endpoint, env

    def hook(self, record, endpoint, env, payload):
        variables = {k: v for k, v in os.environ.items() if not k.startswith('ATLAS_')}
        variables.update({k: env[k] for k in ('ATLAS_DATA_DIR', 'ATLAS_PROJECT_ID')})
        started = time.monotonic()
        out = subprocess.run([str(runtime.BINARY), 'claude-event', str(endpoint), record['id'], record['workspace']],
                             input=json.dumps(dict(payload, session_id=record['id'])), capture_output=True,
                             text=True, timeout=10, env=variables)
        elapsed = time.monotonic() - started
        self.assertEqual((out.returncode, out.stderr), (0, ''))
        return out.stdout, elapsed

    def outside(self, session):
        return [e for e in self.events() if e.get('session_id') == session['id'] and e['kind'] == 'outside']

    def places(self, session):
        return [(e['value'], base64.b64decode(e['file_id']).decode() if e.get('file_id') else None,
                 (e['place']['project'], e['place']['checkout']) if e.get('place') else None)
                for e in self.outside(session)]

    def test_claude_file_tools_and_shell_commands_in_other_projects(self):
        record, endpoint, env = self.stand_in_claude()
        workspace = Path(record['workspace']).resolve()

        def tool(name, call, tool_input, cwd=workspace):
            return {'hook_event_name': 'PostToolUse', 'tool_name': name, 'tool_use_id': call,
                    'tool_input': tool_input, 'tool_response': {'success': True}, 'cwd': str(cwd)}

        steps = [
            tool('Read', 't1', {'file_path': str(self.b / 'src/api.ts')}),
            tool('Edit', 't2', {'file_path': str(self.b_tree / 'src/api.ts')}),
            # A relative Grep path joins the payload's cwd (XP0: Claude's moves with a `cd`).
            tool('Grep', 't3', {'pattern': 'api', 'path': 'src/api.ts'}, cwd=self.b),
            tool('Bash', 't4', {'command': f'cat {self.b}/src/api.ts'}),
            # The file a redirect writes exists by PostToolUse.
            tool('Read', 't6', {'file_path': str(self.a / 'README.md')}),
            # Nothing for a repository Noon doesn't hold, or a loose folder.
            tool('Read', 't7', {'file_path': str(self.c / 'src/api.ts')}),
            tool('Edit', 't8', {'file_path': str(self.loose / 'notes.txt')}),
            tool('Bash', 't9', {'command': f'cat {self.c}/src/api.ts {self.loose}/notes.txt'}),
        ]
        (self.b / 'src/new.ts').write_text('x\n')
        steps.insert(4, tool('Bash', 't5', {'command': f'echo x > {self.b}/src/new.ts'}))
        for step in steps:
            self.assertEqual(self.hook(record, endpoint, env, step)[0], '')
        a, b = self.project, self.project_b
        expected = [('read', 'src/api.ts', (b, 'folder')), ('edit', 'src/api.ts', (b, 'other')),
                    ('search', 'src/api.ts', (b, 'folder')), ('read', 'src/api.ts', (b, 'folder')),
                    ('edit', 'src/new.ts', (b, 'folder')), ('read', 'README.md', (a, 'folder'))]
        self.until(lambda: len(self.outside(record)) >= len(expected), 'the outside records')
        time.sleep(.3)
        self.assertEqual(self.places(record), expected)
        # Every record stays its task's: the journal's project is A's.
        self.assertTrue(all(e['project_id'] == self.project for e in self.outside(record)))
        snapshot = self.client.call('snapshot')
        touch = snapshot['last_touches'][record['id']]
        self.assertEqual((touch['file_id'], touch['kind'], touch['place']),
                         (file_id('README.md'), 'read', {'project': a, 'checkout': 'folder'}))
        counted = snapshot['outside'][record['id']]
        self.assertEqual((counted['reads'], counted['searches'], counted['edits'], counted['project'], counted['checkout']),
                         (3, 1, 2, a, 'folder'))
        # (That an `outside` edit never reaches the task's own overlay is the
        # runtime's unit test, `an_outside_edit_never_reaches_the_tasks_overlay`.)

        # B removed from Noon: later touches there name no file.
        self.client.call('project.remove', {'id': b})
        self.hook(record, endpoint, env, tool('Read', 't10', {'file_path': str(self.b / 'src/api.ts')}))
        time.sleep(.5)
        self.assertEqual(len(self.places(record)), len(expected))
        self.client.call('session.stop', {'id': record['id']})

    def test_a_hook_call_outside_stays_within_its_budget(self):
        record, endpoint, env = self.stand_in_claude()
        workspace = Path(record['workspace']).resolve()
        read = lambda path, n: {'hook_event_name': 'PostToolUse', 'tool_name': 'Read', 'tool_use_id': f'p{n}',
                                'tool_input': {'file_path': str(path)}, 'tool_response': {}, 'cwd': str(workspace)}
        outside = [self.hook(record, endpoint, env, read(self.b / 'src/api.ts', n))[1] for n in range(200)]
        inside = [self.hook(record, endpoint, env, read(workspace / 'README.md', 1000 + n))[1] for n in range(200)]
        p95 = lambda values: statistics.quantiles(values, n=20)[-1] * 1000
        report = {'outside_p95_ms': round(p95(outside), 2), 'inside_p95_ms': round(p95(inside), 2),
                  'outside_median_ms': round(statistics.median(outside) * 1000, 2),
                  'inside_median_ms': round(statistics.median(inside) * 1000, 2)}
        print('XP4 hook timings (whole process, 200 calls each):', json.dumps(report))
        out = os.environ.get('ATLAS_XP4_TIMINGS')
        if out:
            Path(out).write_text(json.dumps(report, indent=2) + '\n')
        # The bar is the work Noon adds (AC2's 30 ms): the whole process,
        # start-up included, stays under it.
        self.assertLess(report['outside_p95_ms'], 30)
        self.assertLess(report['inside_p95_ms'], 30)
        self.client.call('session.stop', {'id': record['id']})

    def test_codex_patches_and_shell_commands_in_other_projects(self):
        session, _ = self.start_codex(fake=self.fake_provider(version='0.169.0'))
        workspace = Path(session['workspace']).resolve()
        relative = os.path.relpath(self.b_tree / 'src/api.ts', workspace)
        patch = ('*** Begin Patch\n'
                 f'*** Update File: {relative}\n@@\n-export const api = 1\n+export const api = 2\n'
                 f'*** Update File: {self.b}/src/api.ts\n@@\n-export const api = 1\n+export const api = 3\n'
                 f'*** Update File: {self.c}/src/api.ts\n@@\n-x\n+y\n'
                 '*** End Patch\n')
        self.emit(session, 'PostToolUse', tool_name='apply_patch', tool_use_id='c1', cwd=str(workspace),
                  tool_input={'command': patch}, tool_response={})
        self.emit(session, 'PostToolUse', tool_name='Bash', tool_use_id='c2', cwd=str(workspace),
                  tool_input={'command': f'cat {self.b}/src/api.ts'}, tool_response={})
        # The payload's cwd is the command's own folder (XP0, Codex 0.166+).
        self.emit(session, 'PostToolUse', tool_name='Bash', tool_use_id='c3', cwd=str(self.b),
                  tool_input={'command': 'grep -n api src/api.ts'}, tool_response={})
        b = self.project_b
        expected = [('edit', 'src/api.ts', (b, 'other')), ('edit', 'src/api.ts', (b, 'folder')),
                    ('read', 'src/api.ts', (b, 'folder')), ('search', 'src/api.ts', (b, 'folder'))]
        self.until(lambda: len(self.outside(session)) >= len(expected), 'the outside records')
        time.sleep(.3)
        self.assertEqual(self.places(session), expected)
        touch = self.client.call('snapshot')['last_touches'][session['id']]
        self.assertEqual(touch['place'], {'project': b, 'checkout': 'folder'})
        self.client.call('session.stop', {'id': session['id']})

    def test_a_shell_task_and_a_workspace_file_are_unchanged(self):
        # A file tool in the workspace is today's `read`, with no place.
        record, endpoint, env = self.stand_in_claude()
        workspace = Path(record['workspace']).resolve()
        self.hook(record, endpoint, env, {'hook_event_name': 'PostToolUse', 'tool_name': 'Read', 'tool_use_id': 'w1',
                                          'tool_input': {'file_path': str(workspace / 'README.md')},
                                          'tool_response': {}, 'cwd': str(workspace)})
        self.until(lambda: any(e['kind'] == 'read' for e in self.events() if e.get('session_id') == record['id']),
                   'the read')
        read = [e for e in self.events() if e.get('session_id') == record['id'] and e['kind'] == 'read'][0]
        self.assertNotIn('place', read)
        self.assertNotIn('place', self.client.call('snapshot')['last_touches'][record['id']])
        self.assertEqual(self.outside(record), [])
        self.client.call('session.stop', {'id': record['id']})


if __name__ == '__main__':
    unittest.main()
