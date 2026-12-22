#!/usr/bin/env python3
"""Explicit already-owned recovery, durable boundaries and real private Git."""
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


class WorkspaceReconciliationTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    ended = inspection.WorkspaceInspectionTests.ended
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

    def sql(self, query, params=()):
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db, db:
            return db.execute(query, params).fetchall()

    def journal(self, session):
        rows=self.sql('SELECT value FROM metadata WHERE key=?', ('workspace_reconciliation:'+session['id'],))
        return json.loads(rows[0][0]) if rows else None

    def base(self, session, value):
        raw=json.loads(self.sql('SELECT data FROM sessions WHERE id=?', (session['id'],))[0][0])
        raw['base_commit']=value
        self.sql('UPDATE sessions SET data=? WHERE id=?', (json.dumps(raw),session['id']))

    def unbind(self, session):
        self.sql('DELETE FROM metadata WHERE key=?', ('worktree_identity:'+session['id'],))

    def reconcile(self, session, error=False):
        return self.client.call('session.workspace.reconcile', {'id':session['id']}, error=error)

    def failed_materialized(self, keep_temp=False):
        action='/usr/bin/git "$@" || exit $?\nprintf retained-temp > '+shlex.quote(str(self.iso/'state.json.tmp'))+'\nexit 0'
        with self.git_fault(action):
            session,_=self.launch();session=self.wait_state(session['id'], {'failed'})
        self.assertEqual(self.metadata()['active_worktrees'][session['branch']]['state'],'Creating')
        self.assertIsNone(session['base_commit']);self.assertIsNone(self.binding(session))
        if not keep_temp:
            (self.iso/'state.json.tmp').rename(self.root/'retained-temp-sentinel')
        return session

    def unchanged_refusal(self, session):
        records=self.stable_records();state=(self.iso/'state.json').read_bytes()
        operation=self.repo/'.git/atlas-operation.lock';lock=operation.read_bytes()
        message=self.reconcile(session,error=True)
        self.assertEqual(self.stable_records(),records)
        self.assertEqual((self.iso/'state.json').read_bytes(),state)
        self.assertEqual(operation.read_bytes(),lock)
        return message

    def test_current_owned_retained_workspace_is_a_true_nonmutating_noop(self):
        session=self.ended();records=self.stable_records();state=(self.iso/'state.json').read_bytes()
        operation=(self.repo/'.git/atlas-operation.lock').read_bytes()
        self.assertIn('workspace_reconciliation_v1',self.client.call('hello')['capabilities'])
        answer=self.reconcile(session);self.assertEqual(answer['kind'],'retained');self.assertFalse(answer['mutation_performed'])
        self.assertEqual(self.stable_records(),records);self.assertEqual((self.iso/'state.json').read_bytes(),state)
        self.assertEqual((self.repo/'.git/atlas-operation.lock').read_bytes(),operation)

    def test_materialized_creating_recovers_original_base_and_preserves_legacy_fields(self):
        session=self.failed_materialized();before=self.stable_records();old=self.metadata()
        old['future_top']={'retain':[1,2]};entry=old['active_worktrees'][session['branch']]
        entry['future_entry']={'opaque':7};entry['atlas_owner']['future_owner']='retained'
        self.write_state(old);original=json.loads(json.dumps(entry));base=entry['base_commit']
        (self.repo/'later.txt').write_text('source advanced');self.git('add','later.txt');self.git('commit','-qm','later source')
        self.assertNotEqual(self.git('rev-parse','HEAD'),base)
        answer=self.reconcile(session);self.assertTrue(answer['mutation_performed']);self.assertEqual(answer['base_commit'],base)
        after=self.state(session['id']);expected=dict(session,base_commit=base);self.assertEqual(after,expected)
        new=self.metadata();promoted=dict(original,state='Locked');self.assertEqual(new['active_worktrees'][session['branch']],promoted)
        self.assertEqual(new['future_top'],old['future_top'])
        records=self.stable_records();self.assertEqual(records['events'],before['events']);self.assertEqual(records['output'],before['output'])
        proof=self.binding(session);self.assertIsNotNone(proof);self.assertEqual(self.journal(session)['state'],'completed')
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.state(session['id']),expected);self.assertEqual(self.binding(session),proof)
        self.assertEqual(self.metadata(),new);self.assertFalse(self.reconcile(session)['mutation_performed'])
        self.assertEqual(self.stable_records(),records);self.assertEqual(self.git('status','--porcelain'),'')

    def test_missing_baseline_with_original_proof_uses_iso_commit_without_rewriting_iso(self):
        session=self.ended();proof=self.binding(session);self.base(session,None);state=(self.iso/'state.json').read_bytes()
        raw=json.loads(self.sql('SELECT data FROM sessions WHERE id=?',(session['id'],))[0][0]);raw['future_session']={'keep':'value'}
        self.sql('UPDATE sessions SET data=? WHERE id=?',(json.dumps(raw),session['id']))
        self.assertTrue(self.reconcile(session)['mutation_performed']);self.assertEqual(self.binding(session),proof)
        self.assertEqual(self.state(session['id']),session);self.assertEqual((self.iso/'state.json').read_bytes(),state)
        after=json.loads(self.sql('SELECT data FROM sessions WHERE id=?',(session['id'],))[0][0])
        self.assertEqual(after['future_session'],raw['future_session'])

    def test_contradictory_baseline_and_foreign_owner_never_gain_proof(self):
        session=self.ended();self.unbind(session);self.base(session,'a'*40)
        self.assertIn('disagree',self.unchanged_refusal(session));self.base(session,session['base_commit'])
        value=self.metadata();value['active_worktrees'][session['branch']]['atlas_owner']['project_id']=str(uuid.uuid4());self.write_state(value)
        self.assertIn('disagree',self.unchanged_refusal(session));self.assertIsNone(self.binding(session))

    def test_original_checkout_and_git_admin_copies_are_refused_without_recapture(self):
        for member in ('root','git_dir'):
            session=self.ended();proof=self.binding(session);path=Path(json.loads(proof)[member]['path']);retained=self.root/('retained-'+member)
            path.rename(retained);shutil.copytree(retained,path,symlinks=True)
            (path/'retain-sentinel').write_text('replacement data')
            self.assertIn('identity changed',self.unchanged_refusal(session));self.assertEqual(self.binding(session),proof)
            self.assertEqual((path/'retain-sentinel').read_text(),'replacement data')
            shutil.rmtree(path);retained.rename(path)

    def test_corrupt_future_and_missing_state_remain_unmodified(self):
        session=self.ended();original=(self.iso/'state.json').read_bytes();value=self.metadata()
        future=json.loads(json.dumps(value));future['active_worktrees'][session['branch']]['atlas_owner']['version']=99
        for data in (b'broken',b'null',b'{"schema_version":99}',b' '*(1024*1024+1),json.dumps(future).encode()):
            (self.iso/'state.json').write_bytes(data);self.unchanged_refusal(session)
        (self.iso/'state.json').write_bytes(original);retained=self.root/'retained-state';self.iso.rename(retained)
        records=self.stable_records();self.assertIn('missing',self.reconcile(session,error=True));self.assertFalse(self.iso.exists());self.assertEqual(self.stable_records(),records)
        retained.rename(self.iso)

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

    def test_unlocked_or_changed_creating_checkout_is_not_relocked_or_retained(self):
        session=self.failed_materialized();workspace=Path(session['workspace'])
        self.git('worktree','unlock',str(workspace));self.assertIn('locked',self.unchanged_refusal(session))
        self.assertNotIn('locked',self.git('worktree','list','--porcelain'))
        self.git('worktree','lock',str(workspace));(workspace/'change.txt').write_text('changed')
        subprocess.run(['/usr/bin/git','-C',str(workspace),'add','change.txt'],check=True)
        subprocess.run(['/usr/bin/git','-C',str(workspace),'commit','-qm','changed creation'],check=True)
        self.assertIn('baseline',self.unchanged_refusal(session));self.assertIsNone(self.journal(session))

    def test_sql_failure_rolls_back_baseline_proof_and_intent_before_iso_transition(self):
        session=self.failed_materialized();records=self.stable_records();state=(self.iso/'state.json').read_bytes()
        self.sql("CREATE TRIGGER deny_reconciliation BEFORE INSERT ON metadata WHEN NEW.key LIKE 'workspace_reconciliation:%' BEGIN SELECT RAISE(ABORT,'fixture durable intent denied'); END")
        self.assertIn('fixture durable intent denied',self.reconcile(session,error=True))
        self.assertEqual(self.stable_records(),records);self.assertEqual((self.iso/'state.json').read_bytes(),state)
        self.assertIsNone(self.binding(session));self.assertIsNone(self.state(session['id'])['base_commit'])

    def test_iso_write_failure_keeps_frozen_intent_and_explicit_retry_completes(self):
        session=self.failed_materialized(keep_temp=True);state=(self.iso/'state.json').read_bytes()
        self.assertIn('transition incomplete',self.reconcile(session,error=True))
        journal=self.journal(session);self.assertEqual(journal['state'],'prepared');proof=self.binding(session)
        self.assertEqual(self.state(session['id'])['base_commit'],journal['owner']['base_commit'])
        self.assertEqual((self.iso/'state.json').read_bytes(),state);self.assertEqual((self.iso/'state.json.tmp').read_bytes(),b'retained-temp')
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.journal(session),journal);self.assertEqual(self.binding(session),proof)
        self.assertEqual((self.iso/'state.json').read_bytes(),state)
        (self.iso/'state.json.tmp').rename(self.root/'retained-temp-sentinel')
        self.assertTrue(self.reconcile(session)['mutation_performed']);self.assertEqual(self.binding(session),proof)
        self.assertEqual(self.journal(session)['state'],'completed');self.assertEqual(self.metadata()['active_worktrees'][session['branch']]['state'],'Locked')

    def test_pending_intent_cannot_borrow_a_replacement_checkout(self):
        session=self.failed_materialized(keep_temp=True);self.reconcile(session,error=True);proof=self.binding(session)
        path=Path(session['workspace']);retained=self.root/'retained-pending-checkout';path.rename(retained);shutil.copytree(retained,path,symlinks=True)
        self.assertIn('identity changed',self.unchanged_refusal(session));self.assertEqual(self.binding(session),proof)
        self.assertEqual(self.journal(session)['state'],'prepared');self.assertTrue(retained.is_dir())

    def test_completion_failure_retries_original_intent_after_iso_commit(self):
        session=self.failed_materialized()
        self.sql("CREATE TRIGGER deny_completion BEFORE UPDATE ON metadata WHEN NEW.key LIKE 'workspace_reconciliation:%' BEGIN SELECT RAISE(ABORT,'fixture completion denied'); END")
        self.assertIn('fixture completion denied',self.reconcile(session,error=True));journal=self.journal(session);proof=self.binding(session)
        self.assertEqual(journal['state'],'prepared');self.assertEqual(self.metadata()['active_worktrees'][session['branch']]['state'],'Locked')
        state=(self.iso/'state.json').read_bytes();self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.journal(session),journal);self.assertEqual(self.binding(session),proof);self.assertEqual((self.iso/'state.json').read_bytes(),state)
        self.sql('DROP TRIGGER deny_completion');self.assertTrue(self.reconcile(session)['mutation_performed'])
        self.assertEqual((self.iso/'state.json').read_bytes(),state);self.assertEqual(self.binding(session),proof)
        self.assertFalse(self.reconcile(session)['mutation_performed'])

    def test_corrupt_future_oversized_or_unsupported_journal_bytes_are_retained(self):
        session=self.ended();self.unbind(session);self.reconcile(session);initial=self.journal(session)
        future=dict(initial,version=99);unsupported=json.loads(json.dumps(initial));unsupported['entry']['state']='FutureLive'
        for value in ('broken','null',json.dumps(future),' '*(64*1024+1),json.dumps(unsupported)):
            self.sql('UPDATE metadata SET value=? WHERE key=?',(value,'workspace_reconciliation:'+session['id']))
            self.unchanged_refusal(session)

    @unittest.skipUnless(os.environ.get('ATLAS_PREVIOUS_WORKTREE_RUNTIME'),'actual reviewed B3 archive required')
    def test_actual_b3_upgrade_explicit_recovery_and_downgrade_preserve_history(self):
        self.client.close();current=runtime.BINARY
        try:
            runtime.BINARY=Path(os.environ['ATLAS_PREVIOUS_WORKTREE_RUNTIME']);self.client=runtime.Client(self.directory);self.client.call('hello')
            session=self.ended('printf B3_EXPLICIT_RECOVERY');self.assertIsNone(self.binding(session));self.client.close()
        finally:runtime.BINARY=current
        self.client=runtime.Client(self.directory);self.client.call('hello');records=self.stable_records();state=(self.iso/'state.json').read_bytes()
        self.assertTrue(self.reconcile(session)['mutation_performed']);self.assertEqual(self.state(session['id']),session)
        proof=self.binding(session);journal=self.journal(session);self.assertEqual((self.iso/'state.json').read_bytes(),state)
        after=self.stable_records();self.assertEqual(after['events'],records['events']);self.assertEqual(after['output'],records['output'])
        self.client.close()
        try:
            runtime.BINARY=Path(os.environ['ATLAS_PREVIOUS_WORKTREE_RUNTIME']);self.client=runtime.Client(self.directory);self.client.call('hello')
            self.assertEqual(self.state(session['id']),session);self.assertIn(b'B3_EXPLICIT_RECOVERY',self.output(session['id']));self.client.close()
        finally:runtime.BINARY=current
        self.client=runtime.Client(self.directory);self.client.call('hello');self.assertEqual(self.binding(session),proof);self.assertEqual(self.journal(session),journal)
        self.assertEqual(self.stable_records(),after)

    def hold_git(self, session):
        config=self.repo/'.git/config';saved=config.read_bytes();config.unlink();os.mkfifo(config)
        self.request(self.client.process,'held-reconcile','session.workspace.reconcile',{'id':session['id']})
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
    def test_held_reconciliation_reserves_only_target_and_keeps_live_input_stop_responsive(self):
        ended=self.ended();self.unbind(ended)
        live,_=self.launch('while IFS= read -r line; do printf "RECOVERY_REPLY=%s\\n" "$line"; done');live=self.wait_state(live['id'],{'running'})
        other,_=self.launch('printf "OTHER_PID=%s\\n" "$$"; sleep 90');other=self.wait_state(other['id'],{'running'})
        deadline=time.monotonic()+2
        while b'OTHER_PID=' not in self.output(other['id']) and time.monotonic()<deadline:time.sleep(.02)
        pid=int(self.output(other['id']).split(b'OTHER_PID=')[1].split()[0]);identity=self.signature(pid)
        self.assertIn('Stop',self.reconcile(live,error=True))
        blocked=self.hold_git(ended)
        try:
            start=time.monotonic();self.control('hello');self.assertLess(time.monotonic()-start,2)
            self.assertIn('already',self.control('session.workspace.reconcile',{'id':ended['id']},error=True))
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
        session=self.failed_materialized();state=(self.iso/'state.json').read_bytes()
        with open(self.iso/'state.lock','rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);self.request(self.client.process,'held-reconcile','session.workspace.reconcile',{'id':session['id']})
            deadline=time.monotonic()+5
            while self.journal(session) is None and time.monotonic()<deadline:time.sleep(.01)
            journal=self.journal(session);self.assertIsNotNone(journal);self.assertEqual(journal['state'],'prepared');proof=self.binding(session)
            start=time.monotonic();self.request(self.client.process,'end-reconciliation','shutdown')
            self.assertEqual(self.client.process.wait(timeout=5),0);self.assertLess(time.monotonic()-start,3.5)
            self.assertEqual(self.journal(session),journal);self.assertEqual((self.iso/'state.json').read_bytes(),state)
            fcntl.flock(lock,fcntl.LOCK_UN)
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.journal(session),journal);self.assertEqual(self.binding(session),proof)
        self.assertEqual((self.iso/'state.json').read_bytes(),state);self.assertTrue(self.reconcile(session)['mutation_performed'])
        self.assertEqual(self.binding(session),proof);self.assertEqual(self.journal(session)['state'],'completed')

    def late_git_change(self, change):
        session=self.failed_materialized();state=(self.iso/'state.json').read_bytes()
        with open(self.iso/'state.lock','rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX)
            self.request(self.client.process,'late-reconcile','session.workspace.reconcile',{'id':session['id']})
            deadline=time.monotonic()+5
            while self.journal(session) is None and time.monotonic()<deadline:time.sleep(.01)
            self.assertIsNotNone(self.journal(session));self.assertEqual(self.journal(session)['state'],'prepared')
            if change=='unlock':self.git('worktree','unlock',session['workspace'])
            else:
                workspace=Path(session['workspace']);(workspace/'late.txt').write_text('late change')
                subprocess.run(['/usr/bin/git','-C',str(workspace),'add','late.txt'],check=True)
                subprocess.run(['/usr/bin/git','-C',str(workspace),'commit','-qm','late creation change'],check=True)
            fcntl.flock(lock,fcntl.LOCK_UN)
        reply=self.client.messages.get(timeout=12);self.assertEqual(reply['id'],'late-reconcile');self.assertIn('error',reply)
        self.assertEqual((self.iso/'state.json').read_bytes(),state,'Late Git change must refuse BEFORE ISO transition')
        self.assertEqual(self.journal(session)['state'],'prepared')
        self.assertEqual(self.metadata()['active_worktrees'][session['branch']]['state'],'Creating')

    def test_actual_git_unlock_during_iso_lock_wait_prevents_transition(self):
        self.late_git_change('unlock')

    def test_creating_head_change_during_iso_lock_wait_prevents_transition(self):
        self.late_git_change('head')

    def test_ownerless_legacy_requires_separate_adoption_without_mutation(self):
        session=self.ended();value=self.metadata();entry=value['active_worktrees'][session['branch']]
        entry.pop('atlas_owner');entry['legacy_future']={'retain':9};self.write_state(value)
        self.assertIn('legacy adoption',self.unchanged_refusal(session));self.assertEqual(self.metadata(),value)

    def test_same_path_registered_repository_copy_is_refused_before_lock_writes(self):
        session=self.ended();retained=self.root/'retained-original-project';self.repo.rename(retained)
        shutil.copytree(retained,self.repo,symlinks=True);(self.repo/'retain-replacement').write_text('unregistered source')
        self.assertIn('identity changed',self.unchanged_refusal(session));self.assertTrue(retained.is_dir())
        self.assertEqual((self.repo/'retain-replacement').read_text(),'unregistered source')

    def test_sigkill_after_prepared_intent_never_reconciles_automatically_on_restart(self):
        session=self.failed_materialized();state=(self.iso/'state.json').read_bytes()
        with open(self.iso/'state.lock','rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);self.request(self.client.process,'crash-reconcile','session.workspace.reconcile',{'id':session['id']})
            deadline=time.monotonic()+5
            while self.journal(session) is None and time.monotonic()<deadline:time.sleep(.01)
            journal=self.journal(session);self.assertIsNotNone(journal);proof=self.binding(session);records=self.stable_records()
            identity=self.signature(self.client.process.pid);self.assertIsNotNone(identity)
            self.client.process.kill();self.assertEqual(self.client.process.wait(timeout=5),-signal.SIGKILL)
            self.assertNotEqual(self.signature(self.client.process.pid),identity);fcntl.flock(lock,fcntl.LOCK_UN)
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.stable_records(),records);self.assertEqual((self.iso/'state.json').read_bytes(),state)
        self.assertEqual(self.journal(session),journal);self.assertEqual(self.binding(session),proof)
        self.assertTrue(self.reconcile(session)['mutation_performed']);self.assertEqual(self.binding(session),proof)

    def late_metadata_change(self, change):
        session=self.failed_materialized()
        with open(self.iso/'state.lock','rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);self.request(self.client.process,'changed-reconcile','session.workspace.reconcile',{'id':session['id']})
            deadline=time.monotonic()+5
            while self.journal(session) is None and time.monotonic()<deadline:time.sleep(.01)
            self.assertIsNotNone(self.journal(session))
            if change=='owner':
                value=self.metadata();value['active_worktrees'][session['branch']]['atlas_owner']['project_id']=str(uuid.uuid4());self.write_state(value)
            else:self.base(session,'a'*40)
            records=self.stable_records();state=(self.iso/'state.json').read_bytes();fcntl.flock(lock,fcntl.LOCK_UN)
        reply=self.client.messages.get(timeout=12);self.assertEqual(reply['id'],'changed-reconcile');self.assertIn('error',reply)
        self.assertEqual(self.stable_records(),records);self.assertEqual((self.iso/'state.json').read_bytes(),state)
        self.assertEqual(self.journal(session)['state'],'prepared')

    def test_owner_change_during_iso_lock_wait_is_preserved(self):
        self.late_metadata_change('owner')

    def test_baseline_change_during_iso_lock_wait_is_preserved(self):
        self.late_metadata_change('base')

    def late_journal_change(self, change):
        session=self.failed_materialized();state=(self.iso/'state.json').read_bytes()
        with open(self.iso/'state.lock','rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX)
            self.request(self.client.process,'late-journal','session.workspace.reconcile',{'id':session['id']})
            deadline=time.monotonic()+5
            while self.journal(session) is None and time.monotonic()<deadline:time.sleep(.01)
            journal=self.journal(session);self.assertIsNotNone(journal);self.assertEqual(journal['state'],'prepared')
            key='workspace_reconciliation:'+session['id']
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
        self.assertTrue(self.reconcile(session)['mutation_performed'])
        self.assertEqual(self.journal(session)['state'],'completed')
        paths=[self.iso/'state.json',self.iso/'state.lock',self.repo/'.git/atlas-operation.lock']
        for restart in (False,True):
            if restart:self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
            records=self.stable_records();before={p:p.read_bytes() for p in paths}
            self.assertFalse(self.reconcile(session)['mutation_performed'])
            self.assertEqual(self.stable_records(),records)
            for path,value in before.items():self.assertEqual(path.read_bytes(),value,str(path))

    def late_database_change(self, suffixes, change='replacement', retry=False):
        session=self.failed_materialized();state=(self.iso/'state.json').read_bytes()
        original=self.root/('retained-database-'+str(uuid.uuid4()));original.mkdir()
        with open(self.iso/'state.lock','rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX)
            self.request(self.client.process,'late-database','session.workspace.reconcile',{'id':session['id']})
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
            self.assertTrue(self.reconcile(session)['mutation_performed']);self.assertEqual(self.binding(session),proof)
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
        session=self.failed_materialized();self.client.call('hello')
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

    def test_two_independent_data_owners_reconcile_without_lost_iso_updates(self):
        first=self.ended();other=runtime.Client(self.root/'other-private-data')
        try:
            project=other.call('project.add',{'path':str(self.repo)})['id']
            second=other.call('session.start',dict(id=str(uuid.uuid4()),project_id=project,title='Other retained fixture',provider='Shell',program='/bin/sh',args=['-c','printf other']))
            deadline=time.monotonic()+12
            while time.monotonic()<deadline:
                second=next(s for s in other.call('snapshot')['sessions'] if s['id']==second['id'])
                if second['state']=='exited':break
                time.sleep(.02)
            self.assertEqual(second['state'],'exited');value=self.metadata();value['future_parallel']={'retain':True}
            originals={s['branch']:json.loads(json.dumps(value['active_worktrees'][s['branch']])) for s in (first,second)}
            for s in (first,second):value['active_worktrees'][s['branch']]['state']='Creating'
            self.write_state(value);inode=(self.repo/'.git/atlas-operation.lock').stat().st_ino
            with open(self.repo/'.git/atlas-operation.lock','rb') as lock:
                fcntl.flock(lock,fcntl.LOCK_EX)
                self.request(self.client.process,'first-parallel','session.workspace.reconcile',{'id':first['id']})
                self.request(other.process,'other-parallel','session.workspace.reconcile',{'id':second['id']})
                fcntl.flock(lock,fcntl.LOCK_UN)
            for client,identity in ((self.client,'first-parallel'),(other,'other-parallel')):
                reply=client.messages.get(timeout=12);self.assertEqual(reply['id'],identity);self.assertNotIn('error',reply);self.assertTrue(reply['result']['mutation_performed'])
            after=self.metadata();self.assertEqual(after['future_parallel'],value['future_parallel'])
            for branch,entry in originals.items():self.assertEqual(after['active_worktrees'][branch],entry)
            self.assertEqual(self.state(first['id']),first)
            self.assertEqual(next(s for s in other.call('snapshot')['sessions'] if s['id']==second['id']),second)
            self.assertEqual((self.repo/'.git/atlas-operation.lock').stat().st_ino,inode)
        finally:other.close()

    @unittest.skipUnless(os.environ.get('ATLAS_PREVIOUS_RECONCILIATION_RUNTIME'),'actual reviewed A16 archive required')
    def test_actual_a16_creating_upgrade_and_downgrade_retains_original_recovery_proof(self):
        self.client.close();current=runtime.BINARY
        try:
            runtime.BINARY=Path(os.environ['ATLAS_PREVIOUS_RECONCILIATION_RUNTIME']);self.client=runtime.Client(self.directory);self.client.call('hello')
            session=self.failed_materialized();self.assertEqual(self.client.call('session.workspace.inspect',{'id':session['id']})['kind'],'materialized')
            self.assertIn('unknown method',self.reconcile(session,error=True));self.client.close()
        finally:runtime.BINARY=current
        self.client=runtime.Client(self.directory);self.client.call('hello');self.assertTrue(self.reconcile(session)['mutation_performed'])
        records=self.stable_records();state=(self.iso/'state.json').read_bytes();proof=self.binding(session);self.client.close()
        try:
            runtime.BINARY=Path(os.environ['ATLAS_PREVIOUS_RECONCILIATION_RUNTIME']);self.client=runtime.Client(self.directory);self.client.call('hello')
            self.assertEqual(self.client.call('session.workspace.inspect',{'id':session['id']})['kind'],'retained');self.client.close()
        finally:runtime.BINARY=current
        self.client=runtime.Client(self.directory);self.client.call('hello');self.assertEqual(self.stable_records(),records)
        self.assertEqual((self.iso/'state.json').read_bytes(),state);self.assertEqual(self.binding(session),proof)


if __name__=='__main__':unittest.main()
