#!/usr/bin/env python3
"""SM12: architecture task context through a real isolated runtime and PTYs; no
paid provider. Systems selected on the map are captured with a draft, checked
against the publication they came from, persisted once, and launched exactly as
captured; older drafts and sessions are untouched and still launch."""
import copy
import json
import os
from pathlib import Path
import sqlite3
import time
import unittest
import uuid

import test_runtime as runtime


class TaskContextTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output

    def publish(self, project=None):
        """Refreshes the map and returns the full publication's header and entities."""
        project = project or self.project
        self.client.call('project.architecture.refresh', {'id': project})
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            state = self.client.call('project.architecture.read', {'id': project})
            if 'full' in state and state['job']['state'] == 'idle':
                break
            time.sleep(.05)
        else:
            self.fail(f'no full publication: {state}')
        header = state['full']
        entities, cursor = [], None
        while True:
            params = {'id': project, 'publication_id': header['publication_id'], 'collection': 'entities'}
            if cursor:
                params['cursor'] = cursor
            page = self.client.call('project.architecture.records', params)
            entities += page['records']
            cursor = page.get('next_cursor')
            if not cursor:
                return header, entities

    def capture(self, header, entities, names=('web',)):
        systems = [{'id': e['id'], 'name': e['name'], 'kind': e['kind'], 'paths': e['owned_paths']}
                   for e in entities if e['name'] in names and e['kind'] in ('application', 'datastore')]
        self.assertEqual(len(systems), len(names), [e['name'] for e in entities])
        return {'project_id': self.project, 'publication_id': header['publication_id'], 'systems': systems}

    def compose(self):
        (self.repo / 'compose.yml').write_text('services:\n  web:\n    image: example/web:1\n  db:\n    image: postgres:16\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'compose')

    def draft(self, context=None, scope=None, title='  literal task\n '):
        value = dict(id=str(uuid.uuid4()), project_id=self.project, title=title, provider='Shell')
        if context is not None:
            value['requested_context'] = context
        if scope is not None:
            value['requested_scope'] = scope
        self.client.call('draft.save', value)
        return value

    def start(self, draft=None, context=None, **overrides):
        value = dict(id=str(uuid.uuid4()), project_id=self.project, title='Shell fixture', provider='Shell',
                     program='/bin/sh', args=['-c', "printf 'READY\\n'; while IFS= read -r line; do printf 'ACK\\n'; done"])
        if draft:
            value.update(draft_id=draft['id'], title=draft['title'])
            for key in ('requested_scope', 'requested_context'):
                if key in draft:
                    value[key] = draft[key]
        if context is not None:
            value['requested_context'] = context
        value.update(overrides)
        record = self.client.call('session.start', value)
        return self.wait_state(record['id'], {'running'}), value

    def test_capability_capture_idempotency_removal_and_restart(self):
        self.assertIn('architecture_task_context_v1', self.client.call('hello')['capabilities'])
        self.compose()
        header, entities = self.publish()
        context = self.capture(header, entities, ('web', 'db'))
        draft = self.draft(context)
        self.client.call('draft.save', draft)  # an exact retry is accepted
        changed = copy.deepcopy(draft)
        changed['requested_context']['systems'].pop()
        self.assertIn('different', self.client.call('draft.save', changed, error=True))
        # The saved draft keeps its capture across a restart, even after the map moves on.
        (self.repo / 'compose.yml').write_text('services:\n  other:\n    image: example/other:1\n')
        self.git('commit', '-qam', 'map changes')
        self.publish()
        self.client.close()
        self.client = runtime.Client(self.directory)
        saved = self.client.call('snapshot')['drafts'][0]
        self.assertEqual(saved['requested_context'], context)
        session, args = self.start(draft)
        self.assertEqual(session['requested_context'], context)
        self.assertNotIn('effective_prompt', session, 'a terminal provider gets no prompt block')
        self.assertEqual(self.client.call('session.start', args)['id'], session['id'])
        self.client.call('draft.remove', {'id': draft['id']})
        db = sqlite3.connect(self.directory / 'atlas.sqlite3')
        self.assertEqual(db.execute('SELECT count(*) FROM metadata WHERE key=?', ('draft_context:' + draft['id'],)).fetchone()[0], 0)
        db.close()
        self.client.close()
        self.client = runtime.Client(self.directory)
        self.assertEqual(self.state(session['id'])['requested_context'], context)

    def test_stale_foreign_changed_and_oversized_captures_are_refused(self):
        self.compose()
        header, entities = self.publish()
        good = self.capture(header, entities)
        stale = copy.deepcopy(good)
        stale['systems'][0]['name'] = 'renamed'
        missing = copy.deepcopy(good)
        missing['systems'][0]['id'] = 'compose:d.Lg.s.bm9wZQ'
        moved = copy.deepcopy(good)
        moved['publication_id'] = 'sha256:' + '0' * 64
        foreign = dict(good, project_id=str(uuid.uuid4()))
        many = dict(good, systems=[dict(good['systems'][0], id=f'compose:x{i}') for i in range(17)])
        big = copy.deepcopy(good)
        big['systems'][0]['paths'] = ['YWFh' * 1000] * 5
        unsafe = copy.deepcopy(good)
        unsafe['systems'][0]['paths'] = ['Li4vZXRj']
        for context in [stale, missing, moved, foreign, many, big, unsafe]:
            draft = dict(id=str(uuid.uuid4()), project_id=self.project, title='Invalid fixture', provider='Shell', requested_context=context)
            self.client.call('draft.save', draft, error=True)
            self.client.call('session.start', dict(draft, program='/bin/sh', args=[]), error=True)
        # A map that changed refuses new captures from the old one (an identical
        # map keeps the same publication, so the capture stays current).
        (self.repo / 'README.md').write_text('changed\n')
        self.git('commit', '-qam', 'readme')
        self.assertEqual(self.publish()[0]['publication_id'], header['publication_id'])
        (self.repo / 'compose.yml').write_text('services:\n  web:\n    image: example/web:1\n  db:\n    image: postgres:16\n  cache:\n    image: redis:7\n')
        self.git('commit', '-qam', 'compose changes')
        self.assertNotEqual(self.publish()[0]['publication_id'], header['publication_id'])
        self.client.call('draft.save', dict(id=str(uuid.uuid4()), project_id=self.project, title='Stale fixture', provider='Shell', requested_context=good), error=True)
        self.assertEqual(self.client.call('snapshot')['drafts'], [])
        self.assertEqual(self.client.call('snapshot')['sessions'], [])
        self.assertEqual(list((self.directory / 'workspaces').iterdir()), [])

    def test_launches_must_match_the_saved_capture(self):
        self.compose()
        header, entities = self.publish()
        draft = self.draft(self.capture(header, entities))
        session, args = self.start(draft)
        changed = copy.deepcopy(args)
        changed.pop('requested_context')
        self.assertIn('different launch', self.client.call('session.start', changed, error=True))
        other = dict(args, id=str(uuid.uuid4()))
        other.pop('requested_context')
        self.assertIn('does not match', self.client.call('session.start', other, error=True))
        self.assertEqual(len(self.client.call('snapshot')['sessions']), 1)

    def test_observed_providers_append_the_block_after_scope(self):
        self.compose()
        header, entities = self.publish()
        context = self.capture(header, entities, ('web', 'db'))
        # The repository's top folder, as the old area picker named it (#52).
        area = {'id': f'dir:{self.project}:Lg', 'name': 'Project files'}
        scope = {'project_id': self.project, 'areas': [{'id': area['id'], 'name': area['name']}]}
        title = 'literal $(touch injected)\n'
        systems = [{'kind': s['kind'], 'name': s['name'], 'paths': []} for s in sorted(context['systems'], key=lambda s: [x['id'] for x in context['systems']].index(s['id']))]
        expected = (title + '\n\nNoon requested areas (context only; file access is unrestricted):\n'
                    + json.dumps(scope['areas'], ensure_ascii=False, separators=(',', ':'))
                    + '\n\nNoon selected systems (context only; file access is unrestricted):\n'
                    + json.dumps(systems, ensure_ascii=False, separators=(',', ':'), sort_keys=True))
        fake = self.root / 'fake-claude'
        fake.write_text("#!/usr/bin/env python3\nimport json,sys\nprint('PROMPT_JSON:'+json.dumps(sys.argv[-1],ensure_ascii=False),flush=True)\nfor line in sys.stdin: pass\n")
        fake.chmod(0o700)
        session, args = self.start(context=context, requested_scope=scope, title=title, provider='Claude Code',
                                   integration='claude_hooks', program=str(fake), args=[])
        self.assertEqual(session['effective_prompt'], expected)
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline and b'PROMPT' not in self.output(session['id']):
            time.sleep(.02)
        self.assertIn(json.dumps(expected, ensure_ascii=False), self.output(session['id']).decode())
        self.assertFalse((Path(session['workspace']) / 'injected').exists())

    def test_pre_context_runtime_data_stays_untouched_and_launchable(self):
        archive = runtime.pre_context_runtime()
        if archive is None:
            self.skipTest(f'not macOS, or this clone lacks {runtime.PRE_CONTEXT_COMMIT[:7]} (shallow?); set ATLAS_PRE_CONTEXT_RUNTIME '
                          'to a runtime built before SM12')
        self.client.close()
        original = runtime.BINARY
        try:
            runtime.BINARY = Path(archive)
            self.client = runtime.Client(self.directory)
            self.assertNotIn('architecture_task_context_v1', self.client.call('hello')['capabilities'])
            old_draft = self.draft()
            old, _ = self.start()
            self.client.call('session.stop', {'id': old['id']})
            old = self.wait_state(old['id'], {'stopped'})
            output = self.output(old['id'])
            # An old runtime refuses the new field instead of misreading it.
            self.client.call('draft.save', dict(id=str(uuid.uuid4()), project_id=self.project, title='x', provider='Shell',
                                                requested_context={'project_id': self.project, 'publication_id': 'sha256:' + 'a' * 64, 'systems': []}), error=True)
            self.client.close()
        finally:
            runtime.BINARY = original
        self.client = runtime.Client(self.directory)
        restored = self.state(old['id'])
        self.assertEqual((restored['base_commit'], restored.get('requested_context')), (old['base_commit'], None))
        self.assertEqual(self.output(old['id']), output)
        saved = [d for d in self.client.call('snapshot')['drafts'] if d['id'] == old_draft['id']][0]
        self.assertNotIn('requested_context', saved)
        session, _ = self.start(old_draft)
        self.assertNotIn('requested_context', session)


if __name__ == '__main__':
    unittest.main()
