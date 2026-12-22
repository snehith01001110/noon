#!/usr/bin/env python3
"""Explicit ownerless legacy adoption, durable boundaries and real private Git."""
import base64
from contextlib import closing
import fcntl
import json
import os
from pathlib import Path
import shlex
import shutil
import signal
import sqlite3
import subprocess
import time
import unittest
import uuid

import test_runtime as runtime
import test_workspace_inspection as inspection
import test_workspace_ownership as ownership
import test_inspection_shutdown as shutdown

# The look at each project's branch 10 s after the runtime starts (OG1) runs Git
# too: kept out, or a slow machine finds it in hold_git beside the held command.
os.environ.setdefault('ATLAS_TEST_LANDED_START_MS', '600000')


class WorkspaceAdoptionTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    binding = inspection.WorkspaceInspectionTests.binding
    stable_records = inspection.WorkspaceInspectionTests.stable_records
    iso = ownership.OwnershipTests.iso
    metadata = ownership.OwnershipTests.metadata
    write_state = ownership.OwnershipTests.write_state
    git_fault = ownership.OwnershipTests.git_fault
    request = shutdown.InspectionShutdownTests.request
    signature = shutdown.InspectionShutdownTests.signature
    unblock = shutdown.InspectionShutdownTests.unblock
    assert_gone = shutdown.InspectionShutdownTests.assert_gone

    def tearDown(self):
        failed=any(test is self for test, _ in self._outcome.result.failures+self._outcome.result.errors)
        try:self.client.close()
        finally:
            if failed:
                self.temp._finalizer.detach()
                print('Retained failed adoption fixture: '+str(self.root),flush=True)
            else:self.temp.cleanup()

    def test_explicit_action_preserves_unknown_fields_dirty_work_and_original_baseline(self):
        session=self.ended();before=self.stable_records();proof=self.binding(session)
        value=self.metadata();entry=value['active_worktrees'][session['branch']]
        entry['future_legacy']={'keep':[7,8]};value['future_state']={'keep':True};self.write_state(value)
        original=json.loads(json.dumps(entry));workspace=Path(session['workspace'])
        (workspace/'advanced.txt').write_text('retained advanced work')
        subprocess.run(['/usr/bin/git','-C',str(workspace),'add','advanced.txt'],check=True)
        subprocess.run(['/usr/bin/git','-C',str(workspace),'commit','-qm','advanced retained work'],check=True)
        (workspace/'dirty.txt').write_text('retained dirty work')
        self.assertNotEqual(subprocess.check_output(['/usr/bin/git','-C',str(workspace),'rev-parse','HEAD'],text=True).strip(),session['base_commit'])
        raw=json.loads(self.sql('SELECT data FROM sessions WHERE id=?',(session['id'],))[0][0]);raw['future_session']={'keep':9}
        self.sql('UPDATE sessions SET data=? WHERE id=?',(json.dumps(raw),session['id']))
        self.assertIn('workspace_legacy_adoption_v1',self.client.call('hello')['capabilities'])
        self.assertIn('legacy adoption',self.client.call('session.workspace.reconcile',{'id':session['id']},error=True))
        answer=self.adopt(session);self.assertEqual(answer['kind'],'adopted');self.assertTrue(answer['mutation_performed'])
        self.assertEqual(answer['base_commit'],session['base_commit']);self.assertEqual(self.state(session['id']),session)
        self.assertEqual(self.binding(session),proof);after=self.metadata();adopted=after['active_worktrees'][session['branch']]
        owner=adopted.pop('atlas_owner');self.assertEqual(adopted,original);self.assertEqual(owner['session_id'],session['id'])
        self.assertEqual(after['future_state'],value['future_state']);self.assertEqual(owner['base_commit'],session['base_commit'])
        self.assertEqual(json.loads(self.sql('SELECT data FROM sessions WHERE id=?',(session['id'],))[0][0])['future_session'],raw['future_session'])
        for key in ['events','output']:self.assertEqual(self.stable_records()[key],before[key])
        self.assertEqual((workspace/'dirty.txt').read_text(),'retained dirty work');self.assertEqual(self.git('status','--porcelain'),'')

    def test_missing_baseline_and_absent_proof_capture_exact_iso_commit_once(self):
        session=self.legacy_missing_proof();entry=self.metadata()['active_worktrees'][session['branch']];base=entry['base_commit']
        (self.repo/'later.txt').write_text('source advance');self.git('add','later.txt');self.git('commit','-qm','later source')
        before=self.stable_records();self.assertTrue(self.adopt(session)['mutation_performed'])
        self.assertEqual(self.state(session['id'])['base_commit'],base);proof=self.binding(session);self.assertIsNotNone(proof)
        self.assertEqual(self.journal(session)['worktree'],json.loads(proof));self.assertEqual(self.journal(session)['entry'],entry)
        self.assertEqual(self.stable_records()['events'],before['events']);self.assertEqual(self.stable_records()['output'],before['output'])
        self.assertNotEqual(self.git('rev-parse','HEAD'),base);self.assertFalse(self.adopt(session)['mutation_performed'])
        self.assertEqual(self.binding(session),proof)

    def test_existing_valid_malformed_future_null_and_foreign_owners_are_never_replaced(self):
        session=inspection.WorkspaceInspectionTests.ended(self);original=self.metadata();owner=original['active_worktrees'][session['branch']]['atlas_owner']
        for candidate in (owner,None,{},dict(owner,version=99),dict(owner,project_id=str(uuid.uuid4()))):
            value=json.loads(json.dumps(original));value['active_worktrees'][session['branch']]['atlas_owner']=candidate;self.write_state(value)
            self.assertIn('owner',self.unchanged_refusal(session).lower());self.assertIsNone(self.journal(session))

    def test_creating_missing_and_unknown_lifecycle_refuse_without_adoption(self):
        session=self.ended();original=self.metadata()
        for state in ('Creating','FutureLive'):
            value=json.loads(json.dumps(original));value['active_worktrees'][session['branch']]['state']=state;self.write_state(value)
            self.unchanged_refusal(session);self.assertIsNone(self.journal(session))
        value=json.loads(json.dumps(original));value['active_worktrees'].pop(session['branch']);self.write_state(value)
        self.unchanged_refusal(session);self.assertIsNone(self.journal(session))

    def test_wrong_iso_path_branch_and_baseline_do_not_gain_ownership(self):
        session=self.ended();original=self.metadata()
        for key,value in [('path',str(self.root/'other')),('branch','atlas/'+str(uuid.uuid4())),('base_commit','a'*40)]:
            current=json.loads(json.dumps(original));current['active_worktrees'][session['branch']][key]=value;self.write_state(current)
            self.unchanged_refusal(session);self.assertIsNone(self.journal(session))

    def test_noncommit_iso_baseline_is_not_recovered_from_head(self):
        session=self.legacy_missing_proof();value=self.metadata();value['active_worktrees'][session['branch']]['base_commit']=self.git('rev-parse','HEAD:README.md');self.write_state(value)
        self.assertIn('not a commit',self.unchanged_refusal(session));self.assertIsNone(self.binding(session));self.assertIsNone(self.journal(session))

    def test_unlocked_legacy_is_never_relocked_or_adopted(self):
        session=self.ended();self.git('worktree','unlock',session['workspace'])
        self.assertIn('locked',self.unchanged_refusal(session));self.assertNotIn('locked',self.git('worktree','list','--porcelain'))

    def test_corrupt_future_oversized_or_unsupported_journal_bytes_are_retained(self):
        session=self.ended();self.adopt(session);initial=self.journal(session)
        unsupported=json.loads(json.dumps(initial));unsupported['entry']['state']='Creating'
        for value in ('broken','null',json.dumps(dict(initial,version=99)),' '*(64*1024+1),json.dumps(unsupported)):
            self.sql('UPDATE metadata SET value=? WHERE key=?',(value,'workspace_adoption:'+session['id']))
            self.unchanged_refusal(session)

    def test_corrupt_future_oversized_and_missing_state_preserve_all_artifacts(self):
        session=self.ended();original=(self.iso/'state.json').read_bytes()
        for data in (b'broken',b'null',b'{"schema_version":99}',b' '*(1024*1024+1)):
            (self.iso/'state.json').write_bytes(data);self.unchanged_refusal(session)
        (self.iso/'state.json').write_bytes(original);retained=self.root/'retained-legacy-state';self.iso.rename(retained)
        records=self.stable_records();self.assertIn('missing',self.adopt(session,error=True));self.assertFalse(self.iso.exists());self.assertEqual(self.stable_records(),records)
        retained.rename(self.iso)

    def test_existing_reconciliation_intent_is_not_reinterpreted_as_legacy(self):
        session=self.ended();self.sql('INSERT INTO metadata(key,value) VALUES(?,?)',('workspace_reconciliation:'+session['id'],'retained conflicting original owner intent'))
        self.assertIn('reconciliation intent',self.unchanged_refusal(session));self.assertIsNone(self.journal(session))

    def test_late_conflicting_reconciliation_intent_before_common_permit_never_prepares(self):
        session=self.legacy_missing_proof();state=(self.iso/'state.json').read_bytes()
        common=self.repo/'.git/atlas-operation.lock'
        with open(common,'rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);original=common.read_bytes()
            # FIFO-blocked owned Git command proves the initial exclusion check
            # has passed; the common permit is still unavailable. No sleep is
            # used to guess worker readiness.
            blocked=self.hold_git(session)
            try:
                self.sql('INSERT INTO metadata(key,value) VALUES(?,?)',('workspace_reconciliation:'+session['id'],'retained late conflicting owner intent'))
                before=self.stable_records()
            finally:self.unblock(blocked)
            fcntl.flock(lock,fcntl.LOCK_UN)
        self.finish_async();reply=next(r for r in self.pending if r['id']=='held-reconcile')
        self.assertIn('error',reply);self.assertIn('reconciliation intent',reply['error']['message'])
        self.assertEqual(self.stable_records(),before);self.assertEqual((self.iso/'state.json').read_bytes(),state)
        self.assertEqual(common.read_bytes(),original);self.assertIsNone(self.journal(session));self.assertIsNone(self.binding(session));self.assertIsNone(self.state(session['id'])['base_commit'])

    def test_late_conflicting_reconciliation_intent_after_prepare_retains_ownerless_proof_until_explicit_retry(self):
        session=self.legacy_missing_proof();state=(self.iso/'state.json').read_bytes();key='workspace_reconciliation:'+session['id']
        with open(self.iso/'state.lock','rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);self.request(self.client.process,'late-cross-intent','session.workspace.adopt',{'id':session['id']})
            deadline=time.monotonic()+5
            while self.journal(session) is None and time.monotonic()<deadline:time.sleep(.01)
            journal=self.journal(session);self.assertIsNotNone(journal);self.assertEqual(journal['state'],'prepared');proof=self.binding(session)
            self.sql('INSERT INTO metadata(key,value) VALUES(?,?)',(key,'retained late conflicting owner intent'));before=self.stable_records();lock_bytes=(self.iso/'state.lock').read_bytes()
            fcntl.flock(lock,fcntl.LOCK_UN)
        reply=self.client.messages.get(timeout=12);self.assertEqual(reply['id'],'late-cross-intent');self.assertIn('error',reply)
        self.assertEqual(self.stable_records(),before);self.assertEqual((self.iso/'state.json').read_bytes(),state);self.assertEqual((self.iso/'state.lock').read_bytes(),lock_bytes)
        self.assertEqual(self.journal(session),journal);self.assertEqual(self.binding(session),proof);self.assertNotIn('atlas_owner',self.metadata()['active_worktrees'][session['branch']])
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello');self.assertEqual(self.stable_records(),before)
        self.unchanged_refusal(session);self.sql('DELETE FROM metadata WHERE key=?',(key,))
        self.assertTrue(self.adopt(session)['mutation_performed']);self.assertEqual(self.binding(session),proof);self.assertEqual(self.journal(session)['state'],'completed')

    def test_completed_adoption_refuses_new_conflicting_reconciliation_intent_without_mutation(self):
        session=self.ended();self.adopt(session);key='workspace_reconciliation:'+session['id']
        self.sql('INSERT INTO metadata(key,value) VALUES(?,?)',(key,'retained conflicting owner intent'))
        self.unchanged_refusal(session);self.assertEqual(self.journal(session)['state'],'completed')
        self.sql('DELETE FROM metadata WHERE key=?',(key,));self.assertFalse(self.adopt(session)['mutation_performed'])

    def test_missing_baseline_preserves_existing_historical_proof(self):
        session=self.ended();proof=self.binding(session);self.base(session,None)
        self.assertTrue(self.adopt(session)['mutation_performed']);self.assertEqual(self.binding(session),proof)
        self.assertEqual(self.state(session['id']),session)

    def test_absent_proof_preserves_existing_original_baseline(self):
        session=self.ended();self.unbind(session);self.assertTrue(self.adopt(session)['mutation_performed'])
        self.assertEqual(self.state(session['id']),session);self.assertIsNotNone(self.binding(session))

    def test_corrupt_future_oversized_workspace_and_project_proofs_are_not_recaptured(self):
        session=self.ended();key='worktree_identity:'+session['id'];original=json.loads(self.binding(session))
        for value in ('broken','null',json.dumps(dict(original,version=99)),'x'*16385):
            self.sql('UPDATE metadata SET value=? WHERE key=?',(value,key));self.unchanged_refusal(session)
            self.assertEqual(self.binding(session),value);self.assertIsNone(self.journal(session))
        self.sql('UPDATE metadata SET value=? WHERE key=?',(json.dumps(original),key))
        key='repository_identity:'+self.project;rows=self.sql('SELECT value FROM metadata WHERE key=?',(key,))
        self.assertTrue(rows)
        self.sql('UPDATE metadata SET value=? WHERE key=?',('broken',key));self.unchanged_refusal(session)
        self.assertIsNone(self.journal(session))

    def test_common_and_iso_lock_contention_are_bounded_and_preserve_legacy_entry(self):
        for location in ('common','iso'):
            session=self.ended();state=(self.iso/'state.json').read_bytes()
            path=self.repo/'.git/atlas-operation.lock' if location=='common' else self.iso/'state.lock'
            with open(path,'rb') as lock:
                fcntl.flock(lock,fcntl.LOCK_EX);start=time.monotonic();message=self.adopt(session,error=True)
                self.assertGreater(time.monotonic()-start,4);self.assertLess(time.monotonic()-start,8)
                self.assertTrue(message);self.assertEqual((self.iso/'state.json').read_bytes(),state)
                self.assertEqual(self.journal(session) is not None,location=='iso')
            self.assertTrue(self.adopt(session)['mutation_performed'])

    def late_evidence_change(self, change):
        session=self.legacy_missing_proof();state=(self.iso/'state.json').read_bytes()
        with open(self.iso/'state.lock','rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);self.request(self.client.process,'late-adoption','session.workspace.adopt',{'id':session['id']})
            deadline=time.monotonic()+5
            while self.journal(session) is None and time.monotonic()<deadline:time.sleep(.01)
            self.assertIsNotNone(self.journal(session));self.assertEqual(self.journal(session)['state'],'prepared')
            if change=='unlock':self.git('worktree','unlock',session['workspace'])
            elif change=='baseline':self.base(session,'a'*40)
            else:
                value=self.metadata();entry=value['active_worktrees'][session['branch']]
                if change=='owner':entry['atlas_owner']={'version':99,'retain':'foreign'}
                elif change=='entry':entry['future_late']={'retain':True}
                else:entry['state']='Creating'
                self.write_state(value)
            before=self.stable_records();state=(self.iso/'state.json').read_bytes();lock_bytes=(self.iso/'state.lock').read_bytes()
            fcntl.flock(lock,fcntl.LOCK_UN)
        reply=self.client.messages.get(timeout=12);self.assertEqual(reply['id'],'late-adoption');self.assertIn('error',reply)
        self.assertEqual(self.stable_records(),before);self.assertEqual((self.iso/'state.json').read_bytes(),state)
        self.assertEqual((self.iso/'state.lock').read_bytes(),lock_bytes);self.assertEqual(self.journal(session)['state'],'prepared')

    def test_late_git_unlock_prevents_owner_write(self):self.late_evidence_change('unlock')
    def test_late_baseline_change_prevents_owner_write(self):self.late_evidence_change('baseline')
    def test_late_foreign_owner_prevents_owner_write(self):self.late_evidence_change('owner')
    def test_late_iso_unknown_field_change_prevents_owner_write(self):self.late_evidence_change('entry')
    def test_late_creating_state_prevents_owner_write(self):self.late_evidence_change('state')

    def test_completed_adoption_does_not_wait_for_or_rewrite_common_or_iso_locks(self):
        session=self.ended();self.adopt(session)
        with open(self.repo/'.git/atlas-operation.lock','rb') as common,open(self.iso/'state.lock','rb') as iso:
            fcntl.flock(common,fcntl.LOCK_EX);fcntl.flock(iso,fcntl.LOCK_EX)
            before=self.stable_records();files={p:p.read_bytes() for p in [self.iso/'state.json',self.iso/'state.lock',self.repo/'.git/atlas-operation.lock']}
            start=time.monotonic();self.assertFalse(self.adopt(session)['mutation_performed']);self.assertLess(time.monotonic()-start,2)
            self.assertEqual(self.stable_records(),before)
            for path,data in files.items():self.assertEqual(path.read_bytes(),data)

    def test_two_independent_private_data_owners_adopt_without_lost_iso_updates(self):
        first=self.ended();other=runtime.Client(self.root/'other-private-data')
        try:
            project=other.call('project.add',{'path':str(self.repo)})['id']
            second=other.call('session.start',dict(id=str(uuid.uuid4()),project_id=project,title='Other legacy fixture',provider='Shell',program='/bin/sh',args=['-c','printf other']))
            deadline=time.monotonic()+12
            while time.monotonic()<deadline:
                second=next(s for s in other.call('snapshot')['sessions'] if s['id']==second['id'])
                if second['state']=='exited':break
                time.sleep(.02)
            self.assertEqual(second['state'],'exited');value=self.metadata();value['future_parallel']={'retain':True}
            value['active_worktrees'][second['branch']].pop('atlas_owner');self.write_state(value)
            originals={s['branch']:json.loads(json.dumps(value['active_worktrees'][s['branch']])) for s in (first,second)}
            inode=(self.repo/'.git/atlas-operation.lock').stat().st_ino
            with open(self.repo/'.git/atlas-operation.lock','rb') as lock:
                fcntl.flock(lock,fcntl.LOCK_EX)
                self.request(self.client.process,'first-parallel','session.workspace.adopt',{'id':first['id']})
                self.request(other.process,'other-parallel','session.workspace.adopt',{'id':second['id']})
                fcntl.flock(lock,fcntl.LOCK_UN)
            for client,identity in ((self.client,'first-parallel'),(other,'other-parallel')):
                reply=client.messages.get(timeout=12);self.assertEqual(reply['id'],identity);self.assertNotIn('error',reply);self.assertTrue(reply['result']['mutation_performed'])
            after=self.metadata();self.assertEqual(after['future_parallel'],value['future_parallel'])
            for session in (first,second):
                entry=after['active_worktrees'][session['branch']];self.assertEqual({k:v for k,v in entry.items() if k!='atlas_owner'},originals[session['branch']])
                self.assertEqual(entry['atlas_owner']['session_id'],session['id'])
            self.assertEqual(self.state(first['id']),first);self.assertEqual(next(s for s in other.call('snapshot')['sessions'] if s['id']==second['id']),second)
            self.assertEqual((self.repo/'.git/atlas-operation.lock').stat().st_ino,inode)
        finally:other.close()

    @unittest.skipUnless(os.environ.get('ATLAS_PREVIOUS_OWNERSHIP_RUNTIME'),'actual reviewed pre-owner archive required')
    def test_actual_ownerless_archive_upgrade_adoption_repeat_restart_and_downgrade(self):
        current=runtime.BINARY;previous=Path(os.environ['ATLAS_PREVIOUS_OWNERSHIP_RUNTIME']);self.client.close()
        try:
            runtime.BINARY=previous;self.client=runtime.Client(self.directory);self.client.call('hello')
            legacy,_=self.launch('printf LEGACY_ADOPTION_HISTORY');old=self.wait_state(legacy['id'],{'exited'})
            draft=dict(id=str(uuid.uuid4()),project_id=self.project,title='Legacy pending draft',provider='Shell');self.client.call('draft.save',draft)
            draft_records=self.sql('SELECT * FROM drafts ORDER BY 1')
            entry=self.metadata()['active_worktrees'][old['branch']];self.assertNotIn('atlas_owner',entry);self.assertIsNone(self.binding(old))
            records=self.stable_records();self.client.close()
        finally:runtime.BINARY=current
        self.client=runtime.Client(self.directory);self.client.call('hello');self.assertEqual(self.state(old['id']),old)
        workspace=Path(old['workspace']);identity=(workspace.stat().st_dev,workspace.stat().st_ino)
        self.assertTrue(self.adopt(old)['mutation_performed']);adopted=self.metadata()['active_worktrees'][old['branch']]
        self.assertEqual({k:v for k,v in adopted.items() if k!='atlas_owner'},entry);proof=self.binding(old);journal=self.journal(old)
        self.assertEqual(self.state(old['id']),old);self.assertIn(b'LEGACY_ADOPTION_HISTORY',self.output(old['id']))
        self.assertEqual((workspace.stat().st_dev,workspace.stat().st_ino),identity)
        after=self.stable_records();self.assertEqual(after['events'],records['events']);self.assertEqual(after['output'],records['output'])
        self.assertFalse(self.adopt(old)['mutation_performed']);self.client.close()
        try:
            runtime.BINARY=previous;self.client=runtime.Client(self.directory);self.client.call('hello')
            self.assertEqual(self.state(old['id']),old);self.assertIn(b'LEGACY_ADOPTION_HISTORY',self.output(old['id']));self.client.close()
        finally:runtime.BINARY=current
        self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.stable_records(),after);self.assertEqual(self.metadata()['active_worktrees'][old['branch']],adopted)
        self.assertEqual(self.binding(old),proof);self.assertEqual(self.journal(old),journal);self.assertFalse(self.adopt(old)['mutation_performed'])
        self.assertEqual(self.sql('SELECT * FROM drafts ORDER BY 1'),draft_records)

    @unittest.skipUnless(os.environ.get('ATLAS_PREVIOUS_ADOPTION_RUNTIME'),'actual reviewed B1/A17 archive required')
    def test_actual_pre_adoption_runtime_refuses_action_and_keeps_legacy_history(self):
        session=self.ended();records=self.stable_records();current=runtime.BINARY;self.client.close()
        try:
            runtime.BINARY=Path(os.environ['ATLAS_PREVIOUS_ADOPTION_RUNTIME']);self.client=runtime.Client(self.directory);self.client.call('hello')
            self.assertIn('unknown method',self.adopt(session,error=True));self.assertEqual(self.state(session['id']),session);self.client.close()
        finally:runtime.BINARY=current
        self.client=runtime.Client(self.directory);self.client.call('hello');self.assertEqual(self.stable_records(),records)
        self.assertTrue(self.adopt(session)['mutation_performed']);self.assertEqual(self.state(session['id']),session)

    def ended(self):
        session=inspection.WorkspaceInspectionTests.ended(self)
        value=self.metadata();value['active_worktrees'][session['branch']].pop('atlas_owner')
        self.write_state(value)
        return session

    def legacy_missing_proof(self, keep_temp=False):
        # A materialized Locked legacy checkout, with missing additive Atlas
        # evidence. Incomplete Creating work is separately refused below.
        session=self.ended();self.unbind(session);self.base(session,None)
        if keep_temp:(self.iso/'state.json.tmp').write_bytes(b'retained-temp')
        return self.state(session['id'])

    def sql(self, query, params=()):
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db, db:
            return db.execute(query, params).fetchall()

    def journal(self, session):
        rows=self.sql('SELECT value FROM metadata WHERE key=?', ('workspace_adoption:'+session['id'],))
        return json.loads(rows[0][0]) if rows else None

    def base(self, session, value):
        raw=json.loads(self.sql('SELECT data FROM sessions WHERE id=?', (session['id'],))[0][0])
        raw['base_commit']=value
        self.sql('UPDATE sessions SET data=? WHERE id=?', (json.dumps(raw),session['id']))

    def unbind(self, session):
        self.sql('DELETE FROM metadata WHERE key=?', ('worktree_identity:'+session['id'],))

    def adopt(self, session, error=False):
        return self.client.call('session.workspace.adopt', {'id':session['id']}, error=error)

    def unchanged_refusal(self, session):
        records=self.stable_records();state=(self.iso/'state.json').read_bytes()
        operation=self.repo/'.git/atlas-operation.lock';lock=operation.read_bytes()
        message=self.adopt(session,error=True)
        self.assertEqual(self.stable_records(),records)
        self.assertEqual((self.iso/'state.json').read_bytes(),state)
        self.assertEqual(operation.read_bytes(),lock)
        return message

    def test_original_checkout_and_git_admin_copies_are_refused_without_recapture(self):
        for member in ('root','git_dir'):
            session=self.ended();proof=self.binding(session);path=Path(json.loads(proof)[member]['path']);retained=self.root/('retained-'+member)
            path.rename(retained);shutil.copytree(retained,path,symlinks=True)
            (path/'retain-sentinel').write_text('replacement data')
            self.assertIn('identity changed',self.unchanged_refusal(session));self.assertEqual(self.binding(session),proof)
            self.assertEqual((path/'retain-sentinel').read_text(),'replacement data')
            shutil.rmtree(path);retained.rename(path)

    def test_symlink_checkout_or_state_never_changes_external_artifacts(self):
        session=self.ended();path=Path(session['workspace']);retained=self.root/'retained-symlink-checkout'
        path.rename(retained);path.symlink_to(retained,target_is_directory=True);self.unchanged_refusal(session)
        self.assertTrue(path.is_symlink());self.assertEqual((retained/'README.md').read_text(),'fixture\n')
        path.unlink();retained.rename(path);state=self.iso/'state.json';external=self.root/'external-state'
        state.rename(external);state.symlink_to(external);old=external.read_bytes();self.unchanged_refusal(session)
        self.assertEqual(external.read_bytes(),old);self.assertTrue(state.is_symlink())

    def test_partial_failed_creation_retains_files_and_all_records(self):
        prefix=str(self.directory/'workspaces');action='for arg in "$@"; do case "$arg" in '+shlex.quote(prefix)+'/*) mkdir -p "$arg"; printf partial > "$arg/retain-me";; esac; done\nexit 57'
        with self.git_fault(action):
            session,_=self.launch();session=self.wait_state(session['id'],{'failed'})
        self.unchanged_refusal(session);self.assertIsNone(self.journal(session));self.assertIsNone(self.binding(session))
        self.assertEqual((Path(session['workspace'])/'retain-me').read_text(),'partial')

    def test_sql_failure_rolls_back_baseline_proof_and_intent_before_iso_transition(self):
        session=self.legacy_missing_proof();records=self.stable_records();state=(self.iso/'state.json').read_bytes()
        self.sql("CREATE TRIGGER deny_reconciliation BEFORE INSERT ON metadata WHEN NEW.key LIKE 'workspace_adoption:%' BEGIN SELECT RAISE(ABORT,'fixture durable intent denied'); END")
        self.assertIn('fixture durable intent denied',self.adopt(session,error=True))
        self.assertEqual(self.stable_records(),records);self.assertEqual((self.iso/'state.json').read_bytes(),state)
        self.assertIsNone(self.binding(session));self.assertIsNone(self.state(session['id'])['base_commit'])

    def test_iso_write_failure_keeps_frozen_intent_and_explicit_retry_completes(self):
        session=self.legacy_missing_proof(keep_temp=True);state=(self.iso/'state.json').read_bytes()
        self.assertIn('owner write incomplete',self.adopt(session,error=True))
        journal=self.journal(session);self.assertEqual(journal['state'],'prepared');proof=self.binding(session)
        self.assertEqual(self.state(session['id'])['base_commit'],journal['owner']['base_commit'])
        self.assertEqual((self.iso/'state.json').read_bytes(),state);self.assertEqual((self.iso/'state.json.tmp').read_bytes(),b'retained-temp')
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.journal(session),journal);self.assertEqual(self.binding(session),proof)
        self.assertEqual((self.iso/'state.json').read_bytes(),state)
        (self.iso/'state.json.tmp').rename(self.root/'retained-temp-sentinel')
        self.assertTrue(self.adopt(session)['mutation_performed']);self.assertEqual(self.binding(session),proof)
        self.assertEqual(self.journal(session)['state'],'completed');self.assertEqual(self.metadata()['active_worktrees'][session['branch']]['state'],'Locked')

    def test_pending_intent_cannot_borrow_a_replacement_checkout(self):
        session=self.legacy_missing_proof(keep_temp=True);self.adopt(session,error=True);proof=self.binding(session)
        path=Path(session['workspace']);retained=self.root/'retained-pending-checkout';path.rename(retained);shutil.copytree(retained,path,symlinks=True)
        self.assertIn('identity changed',self.unchanged_refusal(session));self.assertEqual(self.binding(session),proof)
        self.assertEqual(self.journal(session)['state'],'prepared');self.assertTrue(retained.is_dir())

    def test_completion_failure_retries_original_intent_after_iso_commit(self):
        session=self.legacy_missing_proof()
        self.sql("CREATE TRIGGER deny_completion BEFORE UPDATE ON metadata WHEN NEW.key LIKE 'workspace_adoption:%' BEGIN SELECT RAISE(ABORT,'fixture completion denied'); END")
        self.assertIn('fixture completion denied',self.adopt(session,error=True));journal=self.journal(session);proof=self.binding(session)
        self.assertEqual(journal['state'],'prepared');self.assertEqual(self.metadata()['active_worktrees'][session['branch']]['state'],'Locked')
        state=(self.iso/'state.json').read_bytes();self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.journal(session),journal);self.assertEqual(self.binding(session),proof);self.assertEqual((self.iso/'state.json').read_bytes(),state)
        self.sql('DROP TRIGGER deny_completion');self.assertTrue(self.adopt(session)['mutation_performed'])
        self.assertEqual((self.iso/'state.json').read_bytes(),state);self.assertEqual(self.binding(session),proof)
        self.assertFalse(self.adopt(session)['mutation_performed'])

    def hold_git(self, session):
        config=self.repo/'.git/config';saved=config.read_bytes();config.unlink();os.mkfifo(config)
        self.request(self.client.process,'held-reconcile','session.workspace.adopt',{'id':session['id']})
        deadline=time.monotonic()+3;children=[]
        while time.monotonic()<deadline:
            rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
            children=[int(r.split()[0]) for r in rows if len(r.split(None,2))==3 and r.split(None,2)[1]==str(self.client.process.pid) and '/usr/bin/git' in r and str(self.repo) in r and '--get-regexp' in r]
            if children:break
            time.sleep(.01)
        self.assertEqual(len(children),1);owned={pid:self.signature(pid) for pid in children};self.assertTrue(all(owned.values()))
        self.pending=[];self.controls=0
        return config,saved,owned

    def control(self, method, params=None, error=False):
        self.controls+=1;identity='control-'+str(self.controls);self.request(self.client.process,identity,method,params)
        while True:
            reply=self.client.messages.get(timeout=12);self.assertIsNotNone(reply)
            if reply['id']==identity:
                if error:self.assertIn('error',reply);return reply['error']['message']
                self.assertNotIn('error',reply);return reply['result']
            self.pending.append(reply)

    def finish_async(self):
        if not any(r['id']=='held-reconcile' for r in self.pending):
            reply=self.client.messages.get(timeout=12);self.assertEqual(reply['id'],'held-reconcile');self.pending.append(reply)

    @runtime.left_to_the_mac("seven timed steps inside Git's own 5 s limit")
    def test_held_adoption_reserves_only_target_and_keeps_live_input_stop_responsive(self):
        ended=self.ended();self.unbind(ended)
        live,_=self.launch('while IFS= read -r line; do printf "RECOVERY_REPLY=%s\\n" "$line"; done');live=self.wait_state(live['id'],{'running'})
        other,_=self.launch('printf "OTHER_PID=%s\\n" "$$"; sleep 90');other=self.wait_state(other['id'],{'running'})
        deadline=time.monotonic()+2
        while b'OTHER_PID=' not in self.output(other['id']) and time.monotonic()<deadline:time.sleep(.02)
        pid=int(self.output(other['id']).split(b'OTHER_PID=')[1].split()[0]);identity=self.signature(pid)
        self.assertIn('Stop',self.adopt(live,error=True))
        blocked=self.hold_git(ended)
        try:
            start=time.monotonic();self.control('hello');self.assertLess(time.monotonic()-start,2)
            self.assertIn('already',self.control('session.workspace.adopt',{'id':ended['id']},error=True))
            merge={'id':ended['id'],'request_id':str(uuid.uuid4()),'target_ref':'main','expected_source':ended['base_commit'],'expected_target':ended['base_commit']}
            self.assertIn('reconciliation',self.control('session.integration.merge',merge,error=True));self.assertEqual(self.sql('SELECT count(*) FROM integrations')[0][0],0)
            self.control('session.input',{'id':live['id'],'data':base64.b64encode(b'held-recovery-input\n').decode()})
            deadline=time.monotonic()+2
            while True:
                page=self.control('session.output',{'id':live['id'],'after':0});out=b''.join(base64.b64decode(c['data']) for c in page['chunks'])
                if b'RECOVERY_REPLY=held-recovery-input' in out:break
                self.assertLess(time.monotonic(),deadline)
            self.assertEqual(out.count(b'RECOVERY_REPLY=held-recovery-input'),1)
            start=time.monotonic();self.control('session.stop',{'id':live['id']});self.assertLess(time.monotonic()-start,2)
            self.assertEqual(self.signature(pid),identity)
        finally:self.unblock(blocked);self.finish_async()
        self.assertEqual(self.state(other['id']),other);self.assertEqual(self.signature(pid),identity)
        self.assertEqual(self.journal(ended)['state'],'completed');self.assertEqual(self.state(ended['id']),ended)
        self.wait_state(live['id'],{'stopped'});self.assertEqual(self.git('status','--porcelain'),'')

    def test_shutdown_eof_and_signals_cancel_owned_initial_git_without_metadata_writes(self):
        session=self.ended();self.unbind(session)
        for mode in ('shutdown','eof','sigint','sigterm'):
            records=self.stable_records();state=(self.iso/'state.json').read_bytes();blocked=self.hold_git(session)
            try:
                start=time.monotonic()
                if mode=='shutdown':self.request(self.client.process,'end-reconciliation','shutdown')
                elif mode=='eof':self.client.process.stdin.close()
                else:self.client.process.send_signal(signal.SIGINT if mode=='sigint' else signal.SIGTERM)
                self.assertEqual(self.client.process.wait(timeout=5),0);self.assertLess(time.monotonic()-start,2);self.assert_gone(blocked[2])
            finally:self.unblock(blocked)
            self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
            self.assertEqual(self.stable_records(),records);self.assertEqual((self.iso/'state.json').read_bytes(),state)
            self.assertEqual(self.state(session['id']),session);self.assertIsNone(self.binding(session))

    def test_shutdown_at_iso_lock_retains_prepared_intent_and_releases_runtime_ownership(self):
        session=self.legacy_missing_proof();state=(self.iso/'state.json').read_bytes()
        with open(self.iso/'state.lock','rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);self.request(self.client.process,'held-reconcile','session.workspace.adopt',{'id':session['id']})
            deadline=time.monotonic()+5
            while self.journal(session) is None and time.monotonic()<deadline:time.sleep(.01)
            journal=self.journal(session);self.assertIsNotNone(journal);self.assertEqual(journal['state'],'prepared');proof=self.binding(session)
            start=time.monotonic();self.request(self.client.process,'end-reconciliation','shutdown')
            self.assertEqual(self.client.process.wait(timeout=5),0);self.assertLess(time.monotonic()-start,3.5)
            self.assertEqual(self.journal(session),journal);self.assertEqual((self.iso/'state.json').read_bytes(),state)
            fcntl.flock(lock,fcntl.LOCK_UN)
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.journal(session),journal);self.assertEqual(self.binding(session),proof)
        self.assertEqual((self.iso/'state.json').read_bytes(),state);self.assertTrue(self.adopt(session)['mutation_performed'])
        self.assertEqual(self.binding(session),proof);self.assertEqual(self.journal(session)['state'],'completed')

    def test_same_path_registered_repository_copy_is_refused_before_lock_writes(self):
        session=self.ended();retained=self.root/'retained-original-project';self.repo.rename(retained)
        shutil.copytree(retained,self.repo,symlinks=True);(self.repo/'retain-replacement').write_text('unregistered source')
        self.assertIn('identity changed',self.unchanged_refusal(session));self.assertTrue(retained.is_dir())
        self.assertEqual((self.repo/'retain-replacement').read_text(),'unregistered source')

    def test_sigkill_after_prepared_intent_never_reconciles_automatically_on_restart(self):
        session=self.legacy_missing_proof();state=(self.iso/'state.json').read_bytes()
        with open(self.iso/'state.lock','rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);self.request(self.client.process,'crash-reconcile','session.workspace.adopt',{'id':session['id']})
            deadline=time.monotonic()+5
            while self.journal(session) is None and time.monotonic()<deadline:time.sleep(.01)
            journal=self.journal(session);self.assertIsNotNone(journal);proof=self.binding(session);records=self.stable_records()
            identity=self.signature(self.client.process.pid);self.assertIsNotNone(identity)
            self.client.process.kill();self.assertEqual(self.client.process.wait(timeout=5),-signal.SIGKILL)
            self.assertNotEqual(self.signature(self.client.process.pid),identity);fcntl.flock(lock,fcntl.LOCK_UN)
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.stable_records(),records);self.assertEqual((self.iso/'state.json').read_bytes(),state)
        self.assertEqual(self.journal(session),journal);self.assertEqual(self.binding(session),proof)
        self.assertTrue(self.adopt(session)['mutation_performed']);self.assertEqual(self.binding(session),proof)

    def late_journal_change(self, change):
        session=self.legacy_missing_proof();state=(self.iso/'state.json').read_bytes()
        with open(self.iso/'state.lock','rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX)
            self.request(self.client.process,'late-journal','session.workspace.adopt',{'id':session['id']})
            deadline=time.monotonic()+5
            while self.journal(session) is None and time.monotonic()<deadline:time.sleep(.01)
            journal=self.journal(session);self.assertIsNotNone(journal);self.assertEqual(journal['state'],'prepared')
            key='workspace_adoption:'+session['id']
            if change=='missing':self.sql('DELETE FROM metadata WHERE key=?',(key,))
            else:
                value=('broken' if change=='corrupt' else 'x'*(1088*1024+1) if change=='oversized'
                       else json.dumps(dict(journal,version=99)) if change=='future'
                       else json.dumps(dict(journal,session_id=str(uuid.uuid4()))) if change=='conflict'
                       else json.dumps(dict(journal,unsupported=True)) if change=='unknown'
                       else json.dumps(journal,sort_keys=True,indent=2))
                self.sql('UPDATE metadata SET value=? WHERE key=?',(value,key))
            records=self.stable_records();lock_bytes=(self.iso/'state.lock').read_bytes()
            fcntl.flock(lock,fcntl.LOCK_UN)
        reply=self.client.messages.get(timeout=12);self.assertEqual(reply['id'],'late-journal')
        if change=='serialization':
            self.assertNotIn('error',reply);self.assertTrue(reply['result']['mutation_performed'])
            self.assertEqual(self.journal(session)['state'],'completed')
            self.assertEqual(self.metadata()['active_worktrees'][session['branch']]['state'],'Locked')
        else:
            self.assertIn('error',reply);self.assertEqual(self.stable_records(),records)
            self.assertEqual((self.iso/'state.json').read_bytes(),state)
            self.assertEqual((self.iso/'state.lock').read_bytes(),lock_bytes)

    def test_corrupt_intent_during_iso_lock_wait_refuses_before_mutation(self):
        self.late_journal_change('corrupt')

    def test_future_intent_during_iso_lock_wait_refuses_before_mutation(self):
        self.late_journal_change('future')

    def test_conflicting_intent_during_iso_lock_wait_refuses_before_mutation(self):
        self.late_journal_change('conflict')

    def test_missing_intent_during_iso_lock_wait_refuses_before_mutation(self):
        self.late_journal_change('missing')

    def test_oversized_intent_during_iso_lock_wait_refuses_before_mutation(self):
        self.late_journal_change('oversized')

    def test_unknown_intent_fields_during_iso_lock_wait_refuse_before_mutation(self):
        self.late_journal_change('unknown')

    def test_equivalent_intent_serialization_during_iso_lock_wait_is_supported(self):
        self.late_journal_change('serialization')

    def test_completed_recovery_repeat_and_restart_are_true_nonmutating_noops(self):
        session=self.ended();self.unbind(session)
        self.assertTrue(self.adopt(session)['mutation_performed'])
        self.assertEqual(self.journal(session)['state'],'completed')
        paths=[self.iso/'state.json',self.iso/'state.lock',self.repo/'.git/atlas-operation.lock']
        for restart in (False,True):
            if restart:self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
            records=self.stable_records();before={p:p.read_bytes() for p in paths}
            self.assertFalse(self.adopt(session)['mutation_performed'])
            self.assertEqual(self.stable_records(),records)
            for path,value in before.items():self.assertEqual(path.read_bytes(),value,str(path))

    def late_database_change(self, suffixes, change='replacement', retry=False):
        session=self.legacy_missing_proof();state=(self.iso/'state.json').read_bytes()
        original=self.root/('retained-database-'+str(uuid.uuid4()));original.mkdir()
        with open(self.iso/'state.lock','rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX)
            self.request(self.client.process,'late-database','session.workspace.adopt',{'id':session['id']})
            deadline=time.monotonic()+5
            while self.journal(session) is None and time.monotonic()<deadline:time.sleep(.01)
            journal=self.journal(session);self.assertIsNotNone(journal);self.assertEqual(journal['state'],'prepared')
            records=self.stable_records();proof=self.binding(session);named={}
            for suffix in suffixes:
                path=self.directory/('atlas.sqlite3'+suffix);self.assertTrue(path.is_file());path.rename(original/path.name)
            # Move the complete original file set before opening a fresh DB;
            # otherwise SQLite could consume the still-named original WAL.
            for suffix in suffixes:
                path=self.directory/('atlas.sqlite3'+suffix)
                if change=='symlink':path.symlink_to(original/path.name);named[path]=('symlink',str(original/path.name),(original/path.name).read_bytes())
                elif change=='replacement':
                    if not suffix:
                        with closing(sqlite3.connect(path)) as db,db:
                            db.execute('CREATE TABLE replacement_sentinel(value TEXT)')
                            db.execute("INSERT INTO replacement_sentinel VALUES('untouched replacement')")
                    else:path.write_bytes(b'replacement-sidecar-must-remain-untouched')
                    named[path]=('file',path.read_bytes())
                else:named[path]=('missing',)
            lock_bytes=(self.iso/'state.lock').read_bytes();fcntl.flock(lock,fcntl.LOCK_UN)
        reply=self.client.messages.get(timeout=12);self.assertEqual(reply['id'],'late-database');self.assertIn('error',reply)
        self.assertEqual((self.iso/'state.json').read_bytes(),state);self.assertEqual((self.iso/'state.lock').read_bytes(),lock_bytes)
        # Both worker close and final runtime shutdown must retain replacements;
        # SQLite's default named-sidecar cleanup is not removal authority.
        self.client.close()
        for path,expected in named.items():
            if expected[0]=='file':self.assertEqual(path.read_bytes(),expected[1])
            elif expected[0]=='symlink':
                self.assertTrue(path.is_symlink());self.assertEqual(os.readlink(path),expected[1]);self.assertEqual(Path(expected[1]).read_bytes(),expected[2])
            else:self.assertFalse(path.exists());self.assertFalse(path.is_symlink())
        if retry:
            replacement=self.root/'retained-replacement-database';replacement.mkdir()
            for path in named:
                if path.exists() or path.is_symlink():path.rename(replacement/path.name)
            for path in original.iterdir():path.rename(self.directory/path.name)
            self.client=runtime.Client(self.directory);self.client.call('hello')
            self.assertEqual(self.stable_records(),records);self.assertEqual(self.binding(session),proof)
            self.assertEqual(self.journal(session),journal);self.assertEqual((self.iso/'state.json').read_bytes(),state)
            self.assertTrue(self.adopt(session)['mutation_performed']);self.assertEqual(self.binding(session),proof)
            self.assertEqual((replacement/'atlas.sqlite3').read_bytes(),named[self.directory/'atlas.sqlite3'][1])

    def test_named_database_replacement_during_iso_wait_retains_original_intent(self):
        self.late_database_change(('', '-wal', '-shm'))

    def test_named_wal_replacement_during_iso_wait_is_preserved_through_shutdown(self):
        self.late_database_change(('-wal',))

    def test_named_shm_replacement_during_iso_wait_is_preserved_through_shutdown(self):
        self.late_database_change(('-shm',))

    def test_named_wal_and_shm_replacement_during_iso_wait_is_preserved(self):
        self.late_database_change(('-wal','-shm'))

    def test_missing_named_database_during_iso_wait_is_not_recreated(self):
        self.late_database_change(('',),'missing')

    def test_missing_named_wal_during_iso_wait_is_not_recreated(self):
        self.late_database_change(('-wal',),'missing')

    def test_missing_named_shm_during_iso_wait_is_not_recreated(self):
        self.late_database_change(('-shm',),'missing')

    def test_symlink_named_database_during_iso_wait_and_shutdown_preserves_target(self):
        self.late_database_change(('',),'symlink')

    def test_symlink_named_wal_during_iso_wait_and_shutdown_preserves_target(self):
        self.late_database_change(('-wal',),'symlink')

    def test_symlink_named_shm_during_iso_wait_and_shutdown_preserves_target(self):
        self.late_database_change(('-shm',),'symlink')

    def test_restoring_original_database_after_refusal_retries_original_pending_proof(self):
        self.late_database_change(('', '-wal', '-shm'),retry=True)

    def test_database_snapshot_replacement_before_admission_cannot_borrow_original_session(self):
        session=self.legacy_missing_proof();self.client.call('hello')
        backup=self.root/'replacement-snapshot.sqlite3'
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as source,closing(sqlite3.connect(backup)) as target:
            source.backup(target)
        original=self.root/'retained-original-database';original.mkdir()
        for suffix in ('','-wal','-shm'):
            path=self.directory/('atlas.sqlite3'+suffix)
            if path.exists():path.rename(original/path.name)
        backup.rename(self.directory/'atlas.sqlite3');before=(self.directory/'atlas.sqlite3').read_bytes()
        self.unchanged_refusal(session);self.client.close()
        self.assertEqual((self.directory/'atlas.sqlite3').read_bytes(),before)


if __name__=='__main__':unittest.main()
