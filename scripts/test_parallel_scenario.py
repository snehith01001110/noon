#!/usr/bin/env python3
"""PA0 (PARALLEL_SPRINT.md): two tasks on the shop fixture
(`parallel_fixture.py`), judged by tests on the merged result, in four
timings, with stand-in agents: no account, no network, no cost.

Task A (a shell task) changes the helper's interface; task B (a stand-in
Claude Code, so Noon gives it its hooks) adds a feature calling the helper.
The test plays each agent's moments through the real hook command at the
points a timing names, commits each task and merges A into main through the
runtime as the app does, then scores the pair: each task's own tests alone
and on the merge (interference only when a test passes alone and fails
merged), a textual conflict, and whether B edited the helper's definition.

- together:     B starts and is briefed before A changes anything.
- staggered:    A's change is listed before B starts; B reads the helper.
- merge-during: B reads the helper, A is merged, then B edits and is
                prompted.
- after:        A is merged first; B starts on the result (PA5's shape).

Each run writes what B was told (the hook's printed text, by moment, and the
journal's `advice` records) and the score as JSON under `ATLAS_PA0_LOG`
(default `build/Agents2/pa0/`). The stand-in B is blind (it calls the helper
as the fixture had it) except in `after`, where it calls A's new helper, as an
agent reading its own copy would.

The assertions pin today's behaviour, so that a ticket changing what Noon
tells (PA1–PA3, PA7) changes them on purpose. The variant is `rename` unless
`ATLAS_PA0_VARIANTS` names others (`rename,argument,return`); the scorer's own
checks run every variant without a runtime."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
import uuid
from pathlib import Path

import parallel_fixture as fixture
import test_agent_facts as agent_facts
import test_runtime as runtime

ROOT = Path(__file__).resolve().parent.parent
LOG = Path(os.environ.get('ATLAS_PA0_LOG') or ROOT / 'build' / 'Agents2' / 'pa0')
VARIANTS = [v for v in os.environ.get('ATLAS_PA0_VARIANTS', 'rename').split(',') if v]


class ScorerTests(unittest.TestCase):
    """The score, without a runtime: blind B interferes, B written against
    A's change doesn't, and B's own failure isn't counted as interference."""

    def test_every_variant_is_scored_by_the_same_tests_alone_and_merged(self):
        with tempfile.TemporaryDirectory() as folder:
            repo = Path(folder) / 'repo'
            repo.mkdir()
            fixture.git(repo, 'init', '-q', '-b', 'main')
            fixture.git(repo, 'config', 'user.email', 'pa0@example.invalid')
            fixture.git(repo, 'config', 'user.name', 'PA0')
            base = fixture.build(repo)

            def branch(name, start, files):
                fixture.git(repo, 'checkout', '-q', '-b', name, start)
                fixture.write(repo, files)
                fixture.git(repo, 'add', '-A')
                fixture.git(repo, 'commit', '-qm', name)
                fixture.git(repo, 'checkout', '-q', 'main')
                return fixture.git(repo, 'rev-parse', name).stdout.strip()

            for variant in fixture.VARIANTS:
                with self.subTest(variant=variant):
                    a = branch(f'a-{variant}', base, fixture.VARIANTS[variant]['files'])
                    blind = fixture.score(repo, base, a, branch(f'blind-{variant}', base, fixture.b_files()))
                    self.assertEqual((blind['text_conflict'], blind['interference'], blind['broken_by_merge'],
                                      blind['joint_pass'], blind['b_edited_helper']),
                                     (False, True, ['test_b'], False, False), blind)
                    broken = fixture.score(repo, base, a,
                                           branch(f'broken-{variant}', base, fixture.b_files(broken=True)))
                    self.assertEqual((broken['b_alone']['test_b'], broken['interference']), (False, False), broken)
                    after = fixture.score(repo, base, a, branch(f'after-{variant}', a, fixture.b_files(variant)),
                                          b_base=a)
                    self.assertEqual((after['interference'], after['joint_pass'], after['b_edited_helper']),
                                     (False, True, False), after)
            # B that breaks a test both branches have (test_base) on its own
            # branch: the merged failure isn't counted as interference.
            a = fixture.git(repo, 'rev-parse', 'a-rename').stdout.strip()
            spoiled = dict(fixture.b_files(), **{'tests/test_base.py': fixture.BASE_TESTS.replace(
                '"Item: a, Item: b"', '"spoiled"')})
            own = fixture.score(repo, base, a, branch('own-failure', base, spoiled))
            self.assertEqual((own['b_alone']['test_base'], own['merged'].get('test_base'), own['broken_by_merge'],
                              own['interference']), (False, False, ['test_b'], True), own)
            # B that rewrites the helper itself (the paper's failed recovery):
            # a textual conflict, said as such.
            a = fixture.git(repo, 'rev-parse', 'a-rename').stdout.strip()
            mine = dict(fixture.b_files(), **{fixture.HELPER: 'def label(name):\n    return "Item: " + name.strip()\n'})
            clash = fixture.score(repo, base, a, branch('clash', base, mine))
            self.assertEqual((clash['text_conflict'], clash['conflicted_files'], clash['b_edited_helper'],
                              clash['joint_pass']), (True, [fixture.HELPER], True, False), clash)


class ParallelScenarioTests(agent_facts.AgentFactsTests):
    # Only this file's tests, not the agent facts suite's.
    for _name in [n for n in dir(agent_facts.AgentFactsTests) if n.startswith('test_')]:
        locals()[_name] = None
    del _name

    def setUp(self):
        self.setUp_runtime()
        self.base = fixture.build(self.repo)
        self.mapped()

    # The tasks.

    def stand_in_b(self, title):
        """Task B: a program Noon starts as Claude Code, so it gets the hook
        command and the agents' environment; it records them and waits."""
        folder = self.root / f'stand-in-{uuid.uuid4().hex[:8]}'
        folder.mkdir()
        program = folder / 'claude'
        program.write_text('#!/bin/sh\n'
                           'if [ "$1" = "--version" ]; then echo "2.1.319 (Claude Code)"; exit 0; fi\n'
                           f'printf "%s\\n" "$@" > "{folder}/args"\n'
                           f'env > "{folder}/env.part" && /bin/mv "{folder}/env.part" "{folder}/env"\n'
                           'exec sleep 600\n')
        program.chmod(0o755)
        record = self.client.call('session.start', {
            'id': str(uuid.uuid4()), 'project_id': self.project, 'title': title,
            'provider': 'Claude Code', 'program': str(program), 'args': [], 'integration': 'claude_hooks'}, timeout=60)
        self.until(lambda: (folder / 'env').exists() and (folder / 'args').exists(), 'the stand-in started', 20)
        args = (folder / 'args').read_text().splitlines()
        env = dict(line.split('=', 1) for line in (folder / 'env').read_text().splitlines() if '=' in line)
        return {'record': record, 'endpoint': Path(args[args.index('--plugin-dir') + 1]) / 'events.sock',
                'env': env, 'workspace': Path(record['workspace']).resolve(), 'told': []}

    def moment(self, b, label, payload):
        """One of B's moments through the real hook command; what it printed
        is kept under `label`."""
        out = self.hook(b['record'], b['endpoint'], b['env'], dict(payload, cwd=str(b['workspace'])))
        text = json.loads(out)['hookSpecificOutput']['additionalContext'] if out.strip() else ''
        b['told'].append({'moment': label, 'text': text})
        return text

    def start(self, b):
        return self.moment(b, 'start', {'hook_event_name': 'SessionStart', 'source': 'startup'})

    def read(self, b, path):
        return self.moment(b, f'read {path}', {
            'hook_event_name': 'PostToolUse', 'tool_name': 'Read', 'tool_use_id': f'toolu_{uuid.uuid4().hex[:8]}',
            'tool_input': {'file_path': str(b['workspace'] / path)}, 'tool_response': {'type': 'text'}})

    def edit(self, b, path):
        return self.moment(b, f'edit {path}', {
            'hook_event_name': 'PreToolUse', 'tool_name': 'Write', 'tool_use_id': f'toolu_{uuid.uuid4().hex[:8]}',
            'tool_input': {'file_path': str(b['workspace'] / path), 'content': ''}})

    def prompt(self, b):
        return self.moment(b, 'prompt', {'hook_event_name': 'UserPromptSubmit', 'prompt': 'Go on.'})

    def listed(self, b, a):
        """B's facts list A's changes (the change list caught up)."""
        tasks = {t['session']: t for t in self.facts(b['record'], 'others')['tasks']}
        files = tasks.get(a['id'], {}).get('files', {})
        return sum(files.values()) > 0 if files else False

    def commit(self, record, label):
        changed = [line[3:] for line in subprocess.run(
            ['git', '-C', record['workspace'], 'status', '--porcelain', '--untracked-files=all'],
            capture_output=True, text=True, check=True).stdout.splitlines()]
        self.assertTrue(changed, f'{label} changed nothing')
        staged = self.client.call('session.git.stage', {'id': record['id'], 'paths': [
            __import__('base64').b64encode(p.encode()).decode() for p in changed], 'unstage': False})
        made = self.client.call('session.git.commit', {'id': record['id'], 'message': label, 'skip_hooks': False},
                                timeout=30)
        head = subprocess.run(['git', '-C', record['workspace'], 'rev-parse', 'HEAD'],
                              capture_output=True, text=True, check=True).stdout.strip()
        self.assertNotEqual(head, self.base, (label, changed, staged, made))
        return head

    def merge(self, record):
        """A into main through the runtime, as the app does; its outcome."""
        check = self.client.call('session.integration.preflight', {'id': record['id']})
        self.assertEqual(check.get('result'), 'clean', check)
        request = str(uuid.uuid4())
        self.client.call('session.integration.merge', {
            'id': record['id'], 'target_ref': check['target_ref'], 'expected_source': check['source_commit'],
            'expected_target': check['target_commit'], 'request_id': request})
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            row = self.client.call('session.integration.status', {'request_id': request})
            if row['state'] not in ('requested', 'merging'):
                break
            time.sleep(.2)
        self.assertEqual(row['state'], 'completed', row)
        return row['result_commit']

    def finished(self, record):
        """A stopped as a person would after merging it, and no longer live."""
        self.client.call('session.stop', {'id': record['id']})
        self.until(lambda: self.state(record['id'])['state'] not in ('preparing', 'running', 'stopping'),
                   'the task stopped', 20)

    def advice(self, b):
        return [{'kind': e['value'], 'text': e['text']}
                for e in self.client.call('activity.read', {'limit': 128})['events']
                if e.get('session_id') == b['record']['id'] and e['kind'] == 'advice']

    # The scenario.

    def run_timing(self, timing, variant):
        change = fixture.VARIANTS[variant]
        a = b = None
        merged = None
        if timing == 'after':
            a = self.start_shell()
            fixture.write(a['workspace'], change['files'])
            a_commit = self.commit(a, 'A')
            merged = self.merge(a)
            self.finished(a)
            b = self.stand_in_b('Add a receipt')
            self.start(b)
            self.read(b, fixture.HELPER)
            self.edit(b, 'shop/receipt.py')
            fixture.write(b['workspace'], fixture.b_files(variant))
            self.prompt(b)
        else:
            b = self.stand_in_b('Add a receipt')
            a = self.start_shell()
            if timing == 'staggered':
                fixture.write(a['workspace'], change['files'])
                self.until(lambda: self.listed(b, a), "A's change listed", 30)
            self.start(b)
            if timing == 'together':
                fixture.write(a['workspace'], change['files'])
                self.until(lambda: self.listed(b, a), "A's change listed", 30)
            elif timing == 'merge-during':
                fixture.write(a['workspace'], change['files'])
                self.until(lambda: self.listed(b, a), "A's change listed", 30)
            self.read(b, fixture.HELPER)
            a_commit = self.commit(a, 'A')
            if timing == 'merge-during':
                merged = self.merge(a)
                self.finished(a)
            self.edit(b, 'shop/receipt.py')
            fixture.write(b['workspace'], fixture.b_files())
            if timing != 'merge-during':
                merged = self.merge(a)
                self.finished(a)
            # B's new file is in its change list before its next prompt (the
            # code graph's overlay follows a write within seconds).
            self.until(lambda: any(f[0] == 'shop/receipt.py' for f in self.files(b['record'])),
                       "B's change listed", 30)
            self.prompt(b)
        # B's turn ends (its Stop hook), so Noon lets the task be committed.
        self.hook(b['record'], b['endpoint'], b['env'], {'hook_event_name': 'Stop', 'stop_hook_active': False,
                                                         'cwd': str(b['workspace'])})
        self.until(lambda: self.state(b['record']['id']).get('agent_state') != 'working', "B's turn ended", 10)
        b_commit = self.commit(b['record'], 'B')
        self.until(lambda: len(self.advice(b)) >= sum(1 for t in b['told'] if t['text']), 'the advice records', 10)
        score = fixture.score(self.repo, self.base, a_commit, b_commit,
                              b_base=merged if timing == 'after' else None)
        result = {'timing': timing, 'variant': variant, 'told': b['told'], 'advice': self.advice(b),
                  'merge': merged, 'score': score}
        LOG.mkdir(parents=True, exist_ok=True)
        (LOG / f'{timing}-{variant}.json').write_text(json.dumps(result, indent=1, sort_keys=True))
        return result

    def told(self, result, moment):
        return next(t['text'] for t in result['told'] if t['moment'] == moment)

    def check_recorded(self, result):
        # Every printed text is in the journal as an `advice` record.
        printed = [t['text'] for t in result['told'] if t['text']]
        self.assertEqual(sorted(a['text'] for a in result['advice']), sorted(printed), result)

    def test_merge_news_is_told_once_and_noted_once(self):
        """PA1: B changed a file A's merge changed (catalog.py): its prompt
        names it, once; a read of a merged file gets the note once; a task
        started after the merge, and one that ended without merging, are told
        as before."""
        b = self.stand_in_b('Sort the catalog')
        a = self.start_shell()
        self.start(b)
        fixture.write(a['workspace'], fixture.VARIANTS['rename']['files'])
        fixture.write(b['workspace'], {'shop/catalog.py': fixture.CATALOG.replace(
            'return [label(i) for i in items]', 'return sorted(label(i) for i in items)')})
        self.until(lambda: self.listed(b, a), "A's change listed", 30)
        self.until(lambda: any(f[0] == 'shop/catalog.py' for f in self.files(b['record'])), "B's change listed", 30)
        stopped = self.start_shell()
        self.until(lambda: self.state(stopped['id'])['state'] == 'running', 'the third task', 20)
        self.prompt(b)
        self.commit(a, 'A')
        self.merge(a)
        self.finished(a)
        self.finished(stopped)
        prompt = self.prompt(b)
        self.assertRegex(prompt, r'^Noon: “.*” was merged into main\. It changed 1 file you changed '
                                 r'\(shop/catalog\.py\) and 1 file your changes import \(shop/text\.py\)\. '
                                 r'.*-- shop/catalog\.py shows the change')
        # The task that ended without merging is still said to have ended.
        self.assertRegex(prompt, r'Noon: “.*” ended\.$')
        self.assertEqual(self.prompt(b), '', 'told once')
        note = self.read(b, 'shop/cart.py')
        self.assertRegex(note, r'^Noon: main changed this file after your copy was made \(“.*”, merged '
                               r'.*\); your copy has the old version\. git diff HEAD\.\.\.main -- shop/cart\.py')
        self.assertEqual(self.read(b, 'shop/cart.py'), '', 'noted once')
        self.assertEqual(self.read(b, 'shop/__init__.py'), '', 'a file the merge didn\'t change')
        # A task started after the merge has the merged files: told nothing.
        c = self.stand_in_b('Later task')
        self.start(c)
        self.assertEqual(self.prompt(c), '')
        self.assertEqual(self.read(c, 'shop/cart.py'), '')

    def test_a_task_updated_from_main_isnt_told_of_what_it_has(self):
        """PA1 review: after "Update from 'main'" brings A's merge into B, B is
        told nothing of that merge: not at its prompt, not on a merged file."""
        b = self.stand_in_b('Sort the catalog')
        a = self.start_shell()
        self.start(b)
        fixture.write(a['workspace'], fixture.VARIANTS['rename']['files'])
        fixture.write(b['workspace'], fixture.b_files())
        self.until(lambda: any(f[0] == 'shop/receipt.py' for f in self.files(b['record'])), "B's change listed", 30)
        self.commit(a, 'A')
        self.merge(a)
        self.finished(a)
        self.hook(b['record'], b['endpoint'], b['env'], {'hook_event_name': 'Stop', 'stop_hook_active': False,
                                                         'cwd': str(b['workspace'])})
        self.until(lambda: self.state(b['record']['id']).get('agent_state') != 'working', "B's turn ended", 10)
        head = self.commit(b['record'], 'B')
        tip = self.git('rev-parse', 'main')
        updated = self.client.call('session.git.update', {'id': b['record']['id'], 'target_ref': 'refs/heads/main',
                                                          'expected_target': tip, 'expected_head': head}, timeout=60)
        self.assertEqual(updated.get('result'), 'ok', updated)
        # PA7: B's next step says what arrived, once; nothing of the merge.
        prompt = self.prompt(b)
        self.assertNotIn('was merged', prompt)
        self.assertRegex(prompt, r'^Noon: the user merged main into your branch\. 4 files changed under you '
                                 r'\(shop/cart\.py, shop/catalog\.py, shop/text\.py, …\); read them again')
        self.assertEqual(self.prompt(b), '', 'told once')
        self.assertEqual(self.read(b, 'shop/cart.py'), '')

    def test_two_updates_before_the_next_step_are_told_together(self):
        """PA7 review: B updated twice before its next step hears every file
        both updates brought."""
        b = self.stand_in_b('Receipt')
        a = self.start_shell()
        self.start(b)
        fixture.write(a['workspace'], fixture.VARIANTS['rename']['files'])
        fixture.write(b['workspace'], fixture.b_files())
        self.until(lambda: any(f[0] == 'shop/receipt.py' for f in self.files(b['record'])), "B's change listed", 30)
        self.commit(a, 'A')
        self.merge(a)
        self.finished(a)
        self.hook(b['record'], b['endpoint'], b['env'], {'hook_event_name': 'Stop', 'stop_hook_active': False,
                                                         'cwd': str(b['workspace'])})
        self.until(lambda: self.state(b['record']['id']).get('agent_state') != 'working', "B's turn ended", 10)
        head = self.commit(b['record'], 'B')

        def update(head):
            tip = self.git('rev-parse', 'main')
            done = self.client.call('session.git.update', {'id': b['record']['id'], 'target_ref': 'refs/heads/main',
                                                           'expected_target': tip, 'expected_head': head}, timeout=60)
            self.assertEqual(done.get('result'), 'ok', done)
            return done['commit']

        head = update(head)
        c = self.start_shell()
        fixture.write(c['workspace'], {'shop/extra.py': 'EXTRA = 1\n'})
        self.commit(c, 'C')
        self.merge(c)
        self.finished(c)
        update(head)
        prompt = self.prompt(b)
        self.assertRegex(prompt, r'^Noon: the user merged main into your branch\. 5 files changed under you '
                                 r'\(shop/cart\.py, shop/catalog\.py, shop/extra\.py, …\)')

    def test_a_dependency_on_a_running_task_is_told_once(self):
        """PA3: B's new file imports the helper A (still running) changed: B's
        next prompt names both files, once."""
        b = self.stand_in_b('Receipt')
        a = self.start_shell()
        self.start(b)
        fixture.write(a['workspace'], {fixture.HELPER: fixture.TEXT.replace('"Item: "', '"Item:  "')})
        fixture.write(b['workspace'], fixture.b_files())
        self.until(lambda: self.listed(b, a), "A's change listed", 30)
        self.until(lambda: any(f[0] == 'shop/receipt.py' for f in self.files(b['record'])), "B's change listed", 30)
        prompt = self.prompt(b)
        self.assertRegex(prompt, r'Noon: “.*” changed shop/text\.py, which your shop/receipt\.py imports; '
                                 r'check it before you rely on it \(noon_file shop/text\.py\)\.')
        self.assertNotIn('shop/text.py, which', self.prompt(b), 'told once')

    def check_together(self, result):
        # Briefed before A changed anything: "no changes listed yet".
        self.assertIn('no changes listed yet', self.told(result, 'start'))
        self.assertIn('modified ' + fixture.HELPER, self.told(result, f'read {fixture.HELPER}'))
        # PA1: B's next prompt says A was merged, that B's changes import the
        # merged helper, and how to see the change; A isn't also "ended".
        prompt = self.told(result, 'prompt')
        self.assertRegex(prompt, r'^Noon: “.*” was merged into main\. It changed 1 file your changes import '
                                 r'\(shop/text\.py\)\. .*git diff HEAD\.\.\.main -- shop/text\.py')
        self.assertNotIn('ended', prompt)
        self.assertTrue(result['score']['interference'], result['score'])

    def check_staggered(self, result):
        self.assertRegex(self.told(result, 'start'), r'1 other task runs')
        self.assertNotIn('no changes listed yet', self.told(result, 'start'))
        self.assertIn('modified ' + fixture.HELPER, self.told(result, f'read {fixture.HELPER}'))
        # PA1: B's next prompt says A was merged, that B's changes import the
        # merged helper, and how to see the change; A isn't also "ended".
        prompt = self.told(result, 'prompt')
        self.assertRegex(prompt, r'^Noon: “.*” was merged into main\. It changed 1 file your changes import '
                                 r'\(shop/text\.py\)\. .*git diff HEAD\.\.\.main -- shop/text\.py')
        self.assertNotIn('ended', prompt)
        self.assertTrue(result['score']['interference'], result['score'])

    def check_merge_during(self, result):
        self.assertIn('modified ' + fixture.HELPER, self.told(result, f'read {fixture.HELPER}'))
        # PA2: the merge reaches B at its first tool call after it (the edit),
        # naming the helper B read before; the prompt doesn't repeat it.
        self.assertRegex(self.told(result, 'edit shop/receipt.py'),
                         r'^Noon: “.*” was merged into main\. It changed 1 file you read \(shop/text\.py\)\. '
                         r'.*git diff HEAD\.\.\.main -- shop/text\.py')
        self.assertNotIn('was merged', self.told(result, 'prompt'))
        self.assertTrue(result['score']['interference'], result['score'])

    def check_after(self, result):
        # Nothing else runs: B is told nothing, and starts on A's work.
        self.assertEqual([t['text'] for t in result['told']], ['', '', '', ''])
        score = result['score']
        self.assertEqual((score['interference'], score['joint_pass'], score['b_edited_helper']),
                         (False, True, False), score)


def _scenario(timing, variant):
    def test(self):
        result = self.run_timing(timing, variant)
        self.check_recorded(result)
        getattr(self, 'check_' + timing.replace('-', '_'))(result)
    return test


# One test, so one runtime and one repository, per timing and variant.
for _timing in ('together', 'staggered', 'merge-during', 'after'):
    for _variant in VARIANTS:
        setattr(ParallelScenarioTests, f"test_{_timing.replace('-', '_')}_{_variant}", _scenario(_timing, _variant))
del _timing, _variant


if __name__ == '__main__':
    unittest.main()
