#!/usr/bin/env python3
"""Task context contracts through real isolated runtime/PTYs; no paid provider."""
import base64
import copy
import json
import os
from pathlib import Path
import sqlite3
import time
import unittest
import uuid

import test_runtime as runtime
import test_codex_activity as codex_fixture


class TaskScopeTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output

    def scope(self):
        # The repository's top folder, as the old area picker named it (#52).
        area = {'id': f'dir:{self.project}:Lg', 'name': 'Project files'}
        return {'project_id': self.project, 'areas': [{'id': area['id'], 'name': area['name']}]}

    def draft(self, scope=None, title='  literal task\n '):
        value = dict(id=str(uuid.uuid4()), project_id=self.project, title=title, provider='Shell')
        if scope is not None:
            value['requested_scope'] = scope
        self.client.call('draft.save', value)
        return value

    def start(self, draft=None, scope=None, **overrides):
        value = dict(id=str(uuid.uuid4()), project_id=self.project, title='Shell fixture', provider='Shell',
                     program='/bin/sh', args=['-c', "marker=scope; printf 'PID:%s:%s\\n' \"$$\" \"$marker\"; while IFS= read -r line; do eval \"$line\"; printf 'ACK:%s:%s\\n' \"$$\" \"$marker\"; done"])
        if draft:
            value.update(draft_id=draft['id'], title=draft['title'], requested_scope=draft.get('requested_scope'))
        if scope is not None:
            value['requested_scope'] = scope
        value.update(overrides)
        record = self.client.call('session.start', value)
        return self.wait_state(record['id'], {'running'}), value

    def test_draft_scope_literal_text_atomic_idempotency_and_restart(self):
        scope = self.scope()
        draft = self.draft(scope)
        self.client.call('draft.save', draft)
        changed = copy.deepcopy(draft)
        changed['requested_scope']['areas'][0]['name'] = 'Changed context'
        self.assertIn('different', self.client.call('draft.save', changed, error=True))
        self.client.close(); self.client = runtime.Client(self.directory)
        saved = self.client.call('snapshot')['drafts'][0]
        self.assertEqual(saved['title'], draft['title'])
        self.assertEqual(saved['requested_scope'], scope)
        db = sqlite3.connect(self.directory / 'atlas.sqlite3')
        self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], 5)
        self.client.call('draft.remove', {'id': draft['id']})
        self.assertEqual(db.execute('SELECT count(*) FROM metadata WHERE key=?', ('draft_scope:'+draft['id'],)).fetchone()[0], 0)
        db.close()

    def test_foreign_duplicate_unsafe_empty_and_budget_scope_are_rejected(self):
        good = self.scope()
        cases = [dict(good, project_id='foreign'), dict(good, areas=[]), dict(good, areas=good['areas'] * 2),
                 dict(good, areas=[{'id':'dir:foreign:Lg','name':'Foreign'}]),
                 dict(good, areas=[{'id':'dir:'+self.project+':../../','name':'Unsafe'}]),
                 dict(good, areas=[{'id':good['areas'][0]['id'],'name':'bad\nname'}]),
                 dict(good, areas=[{'id':'dir:'+self.project+':a'+str(i),'name':'Area'} for i in range(17)])]
        for scope in cases:
            draft = dict(id=str(uuid.uuid4()), project_id=self.project, title='Invalid fixture', provider='Shell', requested_scope=scope)
            self.client.call('draft.save', draft, error=True)
            self.client.call('session.start', dict(draft, program='/bin/sh', args=[]), error=True)
        self.assertEqual(self.client.call('snapshot')['drafts'], [])
        self.assertEqual(self.client.call('snapshot')['sessions'], [])
        self.assertEqual(list((self.directory/'workspaces').iterdir()), [])

    def test_scope_changes_reject_launch_retries_and_other_draft_activations(self):
        draft = self.draft(self.scope())
        session, args = self.start(draft)
        self.assertEqual(self.client.call('session.start', args)['id'], session['id'])
        for change in ['name', 'remove']:
            changed = copy.deepcopy(args)
            if change == 'name': changed['requested_scope']['areas'][0]['name'] = 'Different'
            else: changed.pop('requested_scope')
            self.assertIn('different launch', self.client.call('session.start', changed, error=True))
        changed = dict(args, id=str(uuid.uuid4()))
        self.assertIn('already has a task', self.client.call('session.start', changed, error=True))
        changed['requested_scope'] = None
        self.assertIn('does not match', self.client.call('session.start', changed, error=True))
        self.assertEqual(len(self.client.call('snapshot')['sessions']), 1)

    def test_scope_and_unscoped_shells_preserve_baseline_marker_and_input(self):
        scoped, _ = self.start(scope=self.scope())
        unscoped, _ = self.start()
        for record in [scoped, unscoped]:
            self.client.call('session.input', {'id':record['id'], 'data':base64.b64encode(b"printf 'INPUT:%s:%s\\n' \"$$\" \"$marker\"\n").decode()})
            self.client.call('session.changes', {'id':record['id']})
        deadline = time.monotonic()+5
        while time.monotonic()<deadline and any(b'INPUT:' not in self.output(s['id']) for s in [scoped,unscoped]): time.sleep(.02)
        for record in [scoped, unscoped]:
            self.assertIn(b':scope', self.output(record['id']))
            self.assertEqual(self.state(record['id'])['base_commit'], record['base_commit'])
            self.assertFalse(self.state(record['id'])['attention'])
            self.assertNotIn('effective_prompt', record)
        self.assertNotIn('requested_scope', unscoped)
        self.assertEqual(scoped['requested_scope'], self.scope())
        self.assertEqual(self.git('status','--porcelain'), '')

    def test_observed_provider_prompts_append_scope_after_exact_literal_instructions(self):
        scope = self.scope()
        scope['areas'][0]['name'] = 'UI "quoted" / café'
        title = '  -literal $(touch injected)\nsecond line\n '
        expected = title+'\n\nNoon requested areas (context only; file access is unrestricted):\n'+json.dumps(scope['areas'], ensure_ascii=False, separators=(',',':'))
        fake = self.root/'fake-claude'
        fake.write_text('''#!/usr/bin/env python3
import json,sys
print('PROMPT_JSON:'+json.dumps(sys.argv[-1],ensure_ascii=False),flush=True)
for line in sys.stdin: print('ECHO:'+line.strip(),flush=True)
''')
        fake.chmod(0o700)
        for provider, integration, program in [('Claude Code','claude_hooks',fake), ('Codex','codex_hooks',codex_fixture.CodexActivityTests.fake_provider(self))]:
            session, args = self.start(scope=scope, title=title, provider=provider, integration=integration, program=str(program), args=[])
            self.assertEqual(session['title'], title)
            self.assertEqual(session['effective_prompt'], expected)
            self.assertEqual(self.client.call('session.start',args)['effective_prompt'],expected)
            deadline=time.monotonic()+5
            while time.monotonic()<deadline and b'PROMPT' not in self.output(session['id']): time.sleep(.02)
            data=self.output(session['id']).decode()
            if provider=='Claude Code': self.assertIn(json.dumps(expected,ensure_ascii=False),data)
            else: self.assertEqual(json.loads((self.root/'fake-codex.argv').read_text())[-1],expected)
            self.assertFalse((Path(session['workspace'])/'injected').exists())

    def test_saved_scope_survives_draft_removal_area_changes_and_runtime_restart(self):
        draft = self.draft(self.scope())
        session, _ = self.start(draft)
        self.client.call('draft.remove', {'id':draft['id']})
        self.client.call('session.stop', {'id':session['id']}); self.wait_state(session['id'], {'stopped'})
        self.client.close(); self.client=runtime.Client(self.directory)
        restored=self.state(session['id'])
        self.assertEqual(restored['requested_scope'],session['requested_scope'])
        self.assertEqual(restored['base_commit'],session['base_commit'])
        self.assertIn(b':scope',self.output(session['id']))

    def test_actual_pre_scope_runtime_records_activity_output_and_baseline_upgrade(self):
        archive=os.environ.get('ATLAS_PREVIOUS_SCOPE_RUNTIME')
        if not archive: self.skipTest('Set ATLAS_PREVIOUS_SCOPE_RUNTIME to the actual pre-G11-F runtime')
        self.client.close(); original=runtime.BINARY
        try:
            runtime.BINARY=Path(archive); runtime.as_archived_schema(self.directory); self.client=runtime.Client(self.directory)
            draft=self.draft()
            old,_=self.start()
            self.client.call('session.stop',{'id':old['id']});old=self.wait_state(old['id'],{'stopped'})
            activity=self.client.call('activity.read')['events'];output=self.output(old['id']);self.client.close()
        finally: runtime.BINARY=original
        self.client=runtime.Client(self.directory)
        restored=self.state(old['id'])
        self.assertEqual(restored['base_commit'],old['base_commit']);self.assertEqual(self.output(old['id']),output)
        self.assertNotIn('requested_scope',restored)
        self.assertTrue(all(e in self.client.call('activity.read')['events'] for e in activity))
        self.assertNotIn('requested_scope',self.client.call('snapshot')['drafts'][0])
        scoped,_=self.start(scope=self.scope());self.assertIn('requested_scope',scoped)


if __name__ == '__main__': unittest.main(verbosity=2)
