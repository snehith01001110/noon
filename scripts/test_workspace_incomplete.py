#!/usr/bin/env python3
"""Explicit incomplete creation diagnostics preserve real partial work and history."""
from contextlib import closing
import base64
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
import test_workspace_reconciliation as reconciliation
import test_workspace_adoption as adoption
import test_inspection_shutdown as shutdown


class WorkspaceIncompleteTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = adoption.WorkspaceAdoptionTests.tearDown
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
    sql = reconciliation.WorkspaceReconciliationTests.sql
    base = reconciliation.WorkspaceReconciliationTests.base
    unbind = reconciliation.WorkspaceReconciliationTests.unbind
    failed_materialized = reconciliation.WorkspaceReconciliationTests.failed_materialized
    request = shutdown.InspectionShutdownTests.request
    signature = shutdown.InspectionShutdownTests.signature
    unblock = shutdown.InspectionShutdownTests.unblock
    assert_gone = shutdown.InspectionShutdownTests.assert_gone

    def partial(self, missing=False):
        prefix=str(self.directory/'workspaces')
        action='exit 57' if missing else 'for arg in "$@"; do case "$arg" in '+shlex.quote(prefix)+'/*) mkdir -p "$arg"; printf partial-retained > "$arg/retain-me";; esac; done\nexit 57'
        with self.git_fault(action):
            session,_=self.launch();session=self.wait_state(session['id'],{'failed'})
        self.assertEqual(self.metadata()['active_worktrees'][session['branch']]['state'],'Creating')
        self.assertIsNone(self.binding(session));self.assertIsNone(session['base_commit'])
        self.assertEqual(self.client.call('session.workspace.inspect',{'id':session['id']})['kind'],'incomplete')
        return session

    def record(self, session, error=False):
        return self.client.call('session.workspace.record_incomplete', {'id':session['id']},error=error)

    def annotation(self, session):
        rows=self.sql('SELECT value FROM metadata WHERE key=?',('workspace_incomplete:'+session['id'],))
        return json.loads(rows[0][0]) if rows else None

    def snapshot(self):
        result=self.stable_records()
        for table in ['projects','drafts','integrations']:
            result[table]=self.sql('SELECT * FROM '+table+' ORDER BY 1')
        result['iso']=(self.iso/'state.json').read_bytes()
        result['source']=(self.git('rev-parse','HEAD'),self.git('status','--porcelain'),self.git('show-ref'))
        return result

    def refusal(self, session):
        before=self.snapshot();locks={p:p.read_bytes() for p in [self.iso/'state.lock',self.repo/'.git/atlas-operation.lock']}
        message=self.record(session,error=True);self.assertEqual(self.snapshot(),before)
        for p,v in locks.items():self.assertEqual(p.read_bytes(),v,str(p))
        return message

    def test_partial_annotation_preserves_raw_session_unknowns_iso_and_original_base(self):
        session=self.partial();workspace=Path(session['workspace']);inode=workspace.stat().st_ino
        value=self.metadata();entry=value['active_worktrees'][session['branch']]
        entry['future_partial']={'keep':[1,2]};entry['atlas_owner']['future_owner']='retained';value['future_top']=7;self.write_state(value)
        raw=json.loads(self.sql('SELECT data FROM sessions WHERE id=?',(session['id'],))[0][0]);raw['future_session']={'opaque':9}
        self.sql('UPDATE sessions SET data=? WHERE id=?',(json.dumps(raw),session['id']))
        (self.repo/'later.txt').write_text('later source');self.git('add','later.txt');self.git('commit','-qm','later source')
        self.assertNotEqual(entry['base_commit'],self.git('rev-parse','HEAD'))
        before=self.snapshot();answer=self.record(session)
        self.assertEqual(answer['kind'],'incomplete');self.assertTrue(answer['annotation_recorded']);self.assertTrue(answer['mutation_performed'])
        self.assertFalse(answer['cleanup_authorized']);self.assertEqual(answer['reason'],'git_registration_missing')
        after=self.snapshot();expected=dict(before);expected['metadata']=after['metadata']
        self.assertEqual(after,expected)
        old=dict(before['metadata']);new=dict(after['metadata']);marker=new.pop('workspace_incomplete:'+session['id']);self.assertEqual(new,old)
        journal=json.loads(marker);self.assertEqual(journal['entry'],entry);self.assertEqual(journal['session'],raw)
        self.assertEqual(journal['owner']['base_commit'],entry['base_commit']);self.assertEqual(journal['state'],'recorded')
        self.assertEqual(journal['observation']['directory']['inode'],inode);self.assertIsNone(journal['observation']['registration'])
        self.assertIsNone(self.binding(session));self.assertIsNone(self.state(session['id'])['base_commit'])
        self.assertEqual((workspace/'retain-me').read_bytes(),b'partial-retained');self.assertEqual(workspace.stat().st_ino,inode)
        self.assertEqual(self.client.call('session.workspace.inspect',{'id':session['id']})['kind'],'incomplete')

    def test_missing_checkout_stays_absent_and_no_proof_or_baseline_is_inserted(self):
        session=self.partial(missing=True);before=self.snapshot();answer=self.record(session)
        self.assertEqual(answer['reason'],'checkout_missing');self.assertFalse(Path(session['workspace']).exists())
        self.assertIsNone(self.annotation(session)['observation']['directory']);self.assertIsNone(self.binding(session))
        self.assertEqual(self.state(session['id']),session);self.assertEqual(self.snapshot()['iso'],before['iso'])

    def test_existing_original_baseline_is_preserved_without_binding_capture(self):
        session=self.partial();base=self.metadata()['active_worktrees'][session['branch']]['base_commit'];self.base(session,base)
        before=self.snapshot();self.record(session);self.assertEqual(self.state(session['id'])['base_commit'],base)
        self.assertEqual(self.snapshot()['sessions'],before['sessions']);self.assertIsNone(self.binding(session))

    def test_creating_missing_path_with_retained_locked_registration_is_only_annotated(self):
        session=self.failed_materialized();path=Path(session['workspace']);retained=self.root/'retained-materialized-checkout';path.rename(retained)
        before=self.snapshot();registration=self.git('worktree','list','--porcelain');self.record(session)
        self.assertFalse(path.exists());self.assertEqual(self.git('worktree','list','--porcelain'),registration)
        self.assertIsNotNone(self.annotation(session)['observation']['registration']);self.assertIsNone(self.annotation(session)['observation']['directory'])
        self.assertEqual(self.snapshot()['iso'],before['iso']);self.assertTrue((retained/'README.md').exists())

    def test_same_branch_registered_to_a_different_path_refuses_without_touching_it(self):
        session=self.partial();other=self.root/'different-branch-checkout'
        self.git('worktree','add','--lock','-b',session['branch'],str(other),'HEAD')
        before=(other/'README.md').read_bytes();self.assertIn('registration',self.refusal(session))
        self.assertEqual((other/'README.md').read_bytes(),before);self.assertIsNone(self.annotation(session))

    def test_repeated_and_restarted_annotation_is_true_noop_including_lock_payloads(self):
        session=self.partial();self.record(session)
        for restart in (False,True):
            if restart:self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
            before=self.snapshot();locks={p:p.read_bytes() for p in [self.iso/'state.lock',self.repo/'.git/atlas-operation.lock']}
            self.assertFalse(self.record(session)['mutation_performed']);self.assertEqual(self.snapshot(),before)
            for p,v in locks.items():self.assertEqual(p.read_bytes(),v)

    def test_existing_temporary_state_is_preserved_during_sql_only_annotation(self):
        session=self.partial();temp=self.iso/'state.json.tmp';temp.write_bytes(b'unknown-temp-retained')
        self.record(session);self.assertEqual(temp.read_bytes(),b'unknown-temp-retained')
        self.assertEqual(self.metadata()['active_worktrees'][session['branch']]['state'],'Creating')

    def test_materialized_creating_uses_reconciliation_and_never_incomplete_annotation(self):
        session=self.failed_materialized();self.assertIn('reconcile',self.refusal(session))
        self.assertIsNone(self.annotation(session));self.assertIsNone(self.binding(session))

    def test_locked_ownerless_or_owned_workspaces_are_refused(self):
        session=self.ended();self.unbind(session);original=self.metadata()
        for owner in (True,False):
            value=json.loads(json.dumps(original))
            if not owner:value['active_worktrees'][session['branch']].pop('atlas_owner')
            self.write_state(value);self.refusal(session);self.assertIsNone(self.annotation(session))

    def test_ownerless_and_future_or_foreign_creating_owners_are_retained(self):
        session=self.partial();original=self.metadata();owner=original['active_worktrees'][session['branch']]['atlas_owner']
        for changed in (None,{},dict(owner,version=99),dict(owner,project_id=str(uuid.uuid4()))):
            value=json.loads(json.dumps(original));entry=value['active_worktrees'][session['branch']]
            if changed is None:entry.pop('atlas_owner')
            else:entry['atlas_owner']=changed
            self.write_state(value);self.refusal(session);self.assertIsNone(self.annotation(session))

    def test_contradictory_session_and_noncommit_creation_baselines_refuse(self):
        session=self.partial();self.base(session,'a'*40);self.refusal(session);self.base(session,None)
        value=self.metadata();entry=value['active_worktrees'][session['branch']];entry['base_commit']=entry['atlas_owner']['base_commit']='a'*40
        self.write_state(value);self.refusal(session);self.assertIsNone(self.annotation(session))

    def test_foreign_session_target_or_branch_is_refused_without_touching_other_files(self):
        session=self.partial();raw=json.loads(self.sql('SELECT data FROM sessions WHERE id=?',(session['id'],))[0][0])
        other=self.root/'unrelated';other.mkdir();(other/'keep').write_bytes(b'unrelated')
        for key,changed in [('workspace',str(other)),('branch','atlas/'+str(uuid.uuid4()))]:
            value=dict(raw);value[key]=changed;self.sql('UPDATE sessions SET data=? WHERE id=?',(json.dumps(value),session['id']))
            self.refusal(session);self.assertEqual((other/'keep').read_bytes(),b'unrelated')
            self.sql('UPDATE sessions SET data=? WHERE id=?',(json.dumps(raw),session['id']))

    def test_existing_worktree_binding_and_other_recovery_journals_refuse(self):
        owned=self.ended();proof=self.binding(owned);session=self.partial()
        keys=[('worktree_identity:'+session['id'],proof),('workspace_reconciliation:'+session['id'],'{}'),('workspace_adoption:'+session['id'],'{}')]
        for key,value in keys:
            self.sql('INSERT INTO metadata(key,value) VALUES(?,?)',(key,value));self.refusal(session)
            self.sql('DELETE FROM metadata WHERE key=?',(key,))
        self.assertIsNone(self.annotation(session))

    def test_corrupt_future_oversized_and_unknown_annotation_is_never_rewritten(self):
        session=self.partial();key='workspace_incomplete:'+session['id']
        for text in ('broken','null','x'*(1088*1024+1),'{"version":99}',json.dumps({'version':1,'unsupported':True})):
            self.sql('INSERT INTO metadata(key,value) VALUES(?,?)',(key,text));self.refusal(session)
            self.sql('DELETE FROM metadata WHERE key=?',(key,))

    def test_existing_completed_annotation_refuses_changed_session_or_partial_directory(self):
        session=self.partial();self.record(session);raw=self.sql('SELECT data FROM sessions WHERE id=?',(session['id'],))[0][0]
        value=json.loads(raw);value['title']='changed after annotation';self.sql('UPDATE sessions SET data=? WHERE id=?',(json.dumps(value),session['id']))
        self.refusal(session);self.sql('UPDATE sessions SET data=? WHERE id=?',(raw,session['id']))
        path=Path(session['workspace']);path.rename(self.root/'retained-original-partial');path.mkdir();(path/'keep-new').write_bytes(b'new')
        self.refusal(session);self.assertEqual((path/'keep-new').read_bytes(),b'new')

    def test_invalid_future_or_oversized_iso_state_stays_exact(self):
        session=self.partial();state=self.iso/'state.json'
        for text in (b'broken',b'null',b'{"schema_version":99}',b' '*(1024*1024+1)):
            state.write_bytes(text);before=self.stable_records();self.record(session,error=True)
            self.assertEqual(state.read_bytes(),text);self.assertEqual(self.stable_records(),before)

    def test_target_or_workspaces_ancestor_symlinks_preserve_external_contents(self):
        session=self.partial();path=Path(session['workspace']);retained=self.root/'retained-real-partial';path.rename(retained);path.symlink_to(retained,target_is_directory=True)
        self.refusal(session);self.assertTrue(path.is_symlink());self.assertEqual((retained/'retain-me').read_bytes(),b'partial-retained')
        path.unlink();retained.rename(path);parent=path.parent;saved=self.root/'retained-workspaces-parent';parent.rename(saved);parent.symlink_to(saved,target_is_directory=True)
        self.refusal(session);self.assertTrue(parent.is_symlink())

    def test_same_path_repository_copy_is_refused_before_lock_writes(self):
        session=self.partial();saved=self.root/'retained-project';self.repo.rename(saved);shutil.copytree(saved,self.repo,symlinks=True)
        self.assertIn('identity changed',self.refusal(session));self.assertTrue(saved.is_dir())

    def test_missing_iso_home_or_source_repository_is_not_recreated(self):
        session=self.partial();saved=self.root/'retained-state-home';self.iso.rename(saved)
        before=self.stable_records();self.record(session,error=True);self.assertEqual(self.stable_records(),before);self.assertFalse(self.iso.exists())
        saved.rename(self.iso);repo_saved=self.root/'retained-project';self.repo.rename(repo_saved)
        before=self.stable_records();self.record(session,error=True);self.assertEqual(self.stable_records(),before);self.assertFalse(self.repo.exists())

    def test_sql_annotation_denial_preserves_session_iso_and_partial_work(self):
        session=self.partial();self.sql("CREATE TRIGGER deny_annotation BEFORE INSERT ON metadata WHEN NEW.key LIKE 'workspace_incomplete:%' BEGIN SELECT RAISE(FAIL,'annotation-denied'); END")
        before=self.snapshot();self.assertIn('annotation-denied',self.record(session,error=True));self.assertEqual(self.snapshot(),before)
        self.assertIsNone(self.annotation(session));self.assertEqual((Path(session['workspace'])/'retain-me').read_bytes(),b'partial-retained')

    def test_common_lock_contention_is_bounded_and_does_not_record(self):
        session=self.partial();before=self.snapshot();path=self.repo/'.git/atlas-operation.lock';saved=path.read_bytes()
        with path.open('rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);start=time.monotonic();self.record(session,error=True);self.assertLess(time.monotonic()-start,8)
        self.assertEqual(self.snapshot(),before);self.assertEqual(path.read_bytes(),saved)

    def test_state_lock_contention_is_bounded_and_does_not_record(self):
        session=self.partial();before=self.snapshot();path=self.iso/'state.lock';saved=path.read_bytes()
        with path.open('rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);start=time.monotonic();self.record(session,error=True);self.assertLess(time.monotonic()-start,8)
        self.assertEqual(self.snapshot(),before);self.assertEqual(path.read_bytes(),saved)

    def wait_common_owned(self):
        deadline=time.monotonic()+4
        with (self.repo/'.git/atlas-operation.lock').open('rb') as lock:
            while time.monotonic()<deadline:
                try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB);fcntl.flock(lock,fcntl.LOCK_UN)
                except BlockingIOError:return
                time.sleep(.01)
        self.fail('Worker did not acquire owned common lock')

    def late_state_change(self, change, missing=False):
        session=self.partial(missing=missing);state=self.iso/'state.lock'
        with state.open('rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);self.request(self.client.process,'late-record','session.workspace.record_incomplete',{'id':session['id']})
            self.wait_common_owned();saved=state.read_bytes()
            if change=='session':
                raw=json.loads(self.sql('SELECT data FROM sessions WHERE id=?',(session['id'],))[0][0]);raw['title']='late title';self.sql('UPDATE sessions SET data=? WHERE id=?',(json.dumps(raw),session['id']))
            elif change=='owner':
                value=self.metadata();value['active_worktrees'][session['branch']]['atlas_owner']['project_id']=str(uuid.uuid4());self.write_state(value)
            elif change=='partial':
                path=Path(session['workspace']);path.rename(self.root/'retained-before-late-replacement');path.mkdir();(path/'keep').write_bytes(b'replacement')
            elif change=='appeared':Path(session['workspace']).mkdir();(Path(session['workspace'])/'keep').write_bytes(b'appeared')
            else:self.sql('INSERT INTO metadata(key,value) VALUES(?,?)',(change+':'+session['id'],'late-conflict'))
            before=self.snapshot();fcntl.flock(lock,fcntl.LOCK_UN)
        reply=self.client.messages.get(timeout=12);self.assertEqual(reply['id'],'late-record');self.assertIn('error',reply)
        self.assertEqual(self.snapshot(),before);self.assertEqual(state.read_bytes(),saved);self.assertIsNone(self.annotation(session))

    def test_session_change_after_common_acquisition_refuses_before_record(self):self.late_state_change('session')
    def test_owner_change_after_common_acquisition_refuses_before_record(self):self.late_state_change('owner')
    def test_partial_replacement_after_common_acquisition_is_preserved(self):self.late_state_change('partial')
    def test_absent_target_appearing_after_common_acquisition_is_preserved(self):self.late_state_change('appeared',missing=True)
    def test_reconciliation_conflict_after_common_acquisition_is_preserved(self):self.late_state_change('workspace_reconciliation')
    def test_adoption_conflict_after_common_acquisition_is_preserved(self):self.late_state_change('workspace_adoption')

    def test_late_conflict_after_initial_guard_refuses_before_common_payload(self):
        session=self.partial();config=self.repo/'.git/config';saved=config.read_bytes();config.unlink();os.mkfifo(config)
        blocked=(config,saved,{})
        operation=self.repo/'.git/atlas-operation.lock';payload=operation.read_bytes()
        try:
            with operation.open('rb') as lock:
                fcntl.flock(lock,fcntl.LOCK_EX);self.request(self.client.process,'late-common','session.workspace.record_incomplete',{'id':session['id']})
                deadline=time.monotonic()+3
                while time.monotonic()<deadline:
                    rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                    pids=[int(r.split()[0]) for r in rows if len(r.split(None,2))==3 and r.split(None,2)[1]==str(self.client.process.pid) and '/usr/bin/git' in r and str(self.repo) in r and '--get-regexp' in r]
                    if pids:break
                    time.sleep(.02)
                self.assertEqual(len(pids),1);blocked=(config,saved,{pid:self.signature(pid) for pid in pids})
                self.sql('INSERT INTO metadata(key,value) VALUES(?,?)',('workspace_adoption:'+session['id'],'late-conflict'))
                before=self.stable_records();self.unblock(blocked);fcntl.flock(lock,fcntl.LOCK_UN)
            reply=self.client.messages.get(timeout=12);self.assertEqual(reply['id'],'late-common');self.assertIn('error',reply)
            self.assertEqual(self.stable_records(),before);self.assertEqual(operation.read_bytes(),payload);self.assertIsNone(self.annotation(session))
        finally:
            if config.is_fifo():self.unblock(blocked)

    def test_live_input_stop_and_same_session_reservation_remain_responsive(self):
        partial=self.partial();live,_=self.launch('while IFS= read -r line; do printf "INCOMPLETE_REPLY=%s\\n" "$line"; done');live=self.wait_state(live['id'],{'running'})
        with (self.repo/'.git/atlas-operation.lock').open('rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);self.request(self.client.process,'blocked-record','session.workspace.record_incomplete',{'id':partial['id']})
            start=time.monotonic();self.client.call('hello')
            self.assertIn('already in progress',self.record(partial,error=True))
            self.assertIn('Stop',self.record(live,error=True))
            self.client.call('session.input',{'id':live['id'],'data':base64.b64encode(b'INCOMPLETE_LIVE_INPUT\n').decode()})
            deadline=time.monotonic()+2
            while b'INCOMPLETE_REPLY=INCOMPLETE_LIVE_INPUT' not in self.output(live['id']):
                self.assertLess(time.monotonic(),deadline)
            self.client.call('session.stop',{'id':live['id']});self.assertLess(time.monotonic()-start,3)
            fcntl.flock(lock,fcntl.LOCK_UN)
        reply=self.client.messages.get(timeout=12);self.assertEqual(reply['id'],'blocked-record');self.assertNotIn('error',reply)
        self.wait_state(live['id'],{'stopped'});self.assertIn(b'INCOMPLETE_LIVE_INPUT',self.output(live['id']))
        self.assertEqual(self.state(partial['id']),partial)

    def test_blocked_git_after_common_acquisition_preserves_live_controls_and_database_writes(self):
        partial=self.partial();live,_=self.launch('while IFS= read -r line; do printf "ANNOTATION_REPLY=%s\\n" "$line"; done');live=self.wait_state(live['id'],{'running'})
        iso=(self.iso/'state.json').read_bytes();config=self.repo/'.git/config';saved=config.read_bytes();blocked=None
        with (self.iso/'state.lock').open('rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);self.request(self.client.process,'blocked-owned-git','session.workspace.record_incomplete',{'id':partial['id']})
            self.wait_common_owned();config.unlink();os.mkfifo(config)
            try:
                deadline=time.monotonic()+3;pids=[];stable=False
                while time.monotonic()<deadline:
                    rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                    # FIFO replacement can catch any successive identity read,
                    # including rev-parse after the filter-config query finished.
                    # Require the exact runtime-owned source Git group, stable
                    # before AND after controls, rather than one incidental argv.
                    pids=[int(r.split()[0]) for r in rows if len(r.split(None,2))==3 and r.split(None,2)[1]==str(self.client.process.pid) and '/usr/bin/git' in r and '-C '+str(self.repo)+' ' in r]
                    if len(pids)==1:
                        signature=self.signature(pids[0]);time.sleep(.05)
                        if signature is not None and self.signature(pids[0])==signature:stable=True;break
                    time.sleep(.01)
                self.assertTrue(stable,rows);self.assertEqual(len(pids),1,rows);self.assertIsNotNone(self.signature(pids[0]))
                self.assertEqual(int(subprocess.check_output(['ps','-p',str(pids[0]),'-o','pgid='],text=True)),pids[0])
                blocked=(config,saved,{pid:self.signature(pid) for pid in pids})
                with closing(sqlite3.connect(self.directory/'atlas.sqlite3',timeout=.5)) as writer,writer:
                    writer.execute('BEGIN IMMEDIATE');writer.execute("INSERT INTO metadata(key,value) VALUES('private_concurrent_writer','retained')")
                start=time.monotonic();self.client.call('hello');self.client.call('session.input',{'id':live['id'],'data':base64.b64encode(b'RECORDING_RESPONSIVE\n').decode()})
                deadline=time.monotonic()+2
                while b'ANNOTATION_REPLY=RECORDING_RESPONSIVE' not in self.output(live['id']):self.assertLess(time.monotonic(),deadline)
                self.client.call('session.stop',{'id':live['id']});self.assertLess(time.monotonic()-start,3)
                for pid,signature in blocked[2].items():self.assertEqual(self.signature(pid),signature,'Owned Git must remain blocked throughout writer/input/Stop checks')
            finally:
                self.unblock(blocked or (config,saved,{}));fcntl.flock(lock,fcntl.LOCK_UN)
        reply=self.client.messages.get(timeout=12);self.assertEqual(reply['id'],'blocked-owned-git');self.assertNotIn('error',reply)
        self.assertEqual(self.state(partial['id']),partial);self.assertEqual((self.iso/'state.json').read_bytes(),iso)
        self.assertEqual(self.sql("SELECT value FROM metadata WHERE key='private_concurrent_writer'"),[('retained',)])

    def test_protocol_rejects_extra_authority_or_unsupported_version_without_mutation(self):
        session=self.partial();before=self.snapshot();self.assertIn('workspace_incomplete_annotation_v1',self.client.call('hello')['capabilities'])
        self.assertIn('unknown field',self.client.call('session.workspace.record_incomplete',{'id':session['id'],'remove':True},error=True))
        self.client.call('session.workspace.record_incomplete',{'id':session['id']},version=99,error=True)
        self.assertEqual(self.snapshot(),before)

    def test_canceled_preparation_records_absent_creating_without_restarting_provider(self):
        marker=self.root/'private-worker-entered';provider=self.root/'provider-never-started'
        with self.git_fault('printf entered > '+shlex.quote(str(marker))+'\nsleep 90\nexit 57'):
            session,_=self.launch('printf invoked > '+shlex.quote(str(provider)))
            deadline=time.monotonic()+5
            while not marker.exists() and time.monotonic()<deadline:time.sleep(.01)
            self.assertTrue(marker.exists());self.client.call('session.stop',{'id':session['id']})
            session=self.wait_state(session['id'],{'interrupted'})
        self.assertFalse(provider.exists());self.assertFalse(Path(session['workspace']).exists())
        before=self.snapshot();self.record(session);self.assertFalse(provider.exists())
        self.assertEqual(self.state(session['id']),session);self.assertEqual(self.snapshot()['iso'],before['iso'])

    def test_shutdown_drains_owned_annotation_wait_without_recording_or_replay(self):
        session=self.partial();before=self.snapshot();operation=self.repo/'.git/atlas-operation.lock';payload=operation.read_bytes()
        with operation.open('rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);self.request(self.client.process,'draining-record','session.workspace.record_incomplete',{'id':session['id']})
            self.client.call('hello');self.assertIn('already',self.record(session,error=True))
            self.request(self.client.process,'draining-shutdown','shutdown')
            self.assertEqual(self.client.process.wait(timeout=9),0);fcntl.flock(lock,fcntl.LOCK_UN)
        self.client.close();self.assertEqual(self.snapshot(),before);self.assertEqual(operation.read_bytes(),payload)
        self.client=runtime.Client(self.directory);self.client.call('hello');self.assertEqual(self.snapshot(),before)
        self.assertIsNone(self.annotation(session));self.record(session)

    def late_database(self, suffixes, restore=False):
        session=self.partial();before=self.snapshot();original=self.root/'retained-original-database';original.mkdir()
        state=self.iso/'state.lock';state_bytes=state.read_bytes();named={}
        with state.open('rb') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX);self.request(self.client.process,'changed-database','session.workspace.record_incomplete',{'id':session['id']})
            self.wait_common_owned()
            for suffix in suffixes:
                path=self.directory/('atlas.sqlite3'+suffix);self.assertTrue(path.is_file());path.rename(original/path.name)
            for suffix in suffixes:
                path=self.directory/('atlas.sqlite3'+suffix)
                if suffix:path.write_bytes(b'replacement-sidecar-retained')
                else:
                    with closing(sqlite3.connect(path)) as db,db:
                        db.execute('CREATE TABLE replacement_sentinel(value TEXT)');db.execute("INSERT INTO replacement_sentinel VALUES('unrelated replacement')")
                named[path]=path.read_bytes()
            fcntl.flock(lock,fcntl.LOCK_UN)
        reply=self.client.messages.get(timeout=12);self.assertEqual(reply['id'],'changed-database');self.assertIn('error',reply)
        self.client.close();self.assertEqual((self.iso/'state.json').read_bytes(),before['iso']);self.assertEqual(state.read_bytes(),state_bytes)
        for p,v in named.items():self.assertEqual(p.read_bytes(),v,str(p))
        if restore:
            replacements=self.root/'retained-database-replacements';replacements.mkdir()
            for p in named:p.rename(replacements/p.name)
            for p in original.iterdir():p.rename(self.directory/p.name)
            self.client=runtime.Client(self.directory);self.client.call('hello');self.assertEqual(self.snapshot(),before)
            self.record(session);self.assertEqual(self.state(session['id']),session)
            for p,v in named.items():self.assertEqual((replacements/p.name).read_bytes(),v)

    def test_full_database_family_replacement_is_preserved_through_owned_shutdown(self):self.late_database(('', '-wal', '-shm'))
    def test_wal_replacement_is_preserved_through_owned_shutdown(self):self.late_database(('-wal',))
    def test_shm_replacement_is_preserved_through_owned_shutdown(self):self.late_database(('-shm',))
    def test_original_database_restoration_allows_explicit_retry_without_automatic_annotation(self):self.late_database(('', '-wal', '-shm'),restore=True)

    @unittest.skipUnless(os.environ.get('ATLAS_PREVIOUS_INCOMPLETE_RUNTIME'),'actual accepted B2 archive required')
    def test_actual_b2_partial_upgrade_and_compatible_downgrade_preserve_original_records(self):
        self.client.close();current=runtime.BINARY
        try:
            runtime.BINARY=Path(os.environ['ATLAS_PREVIOUS_INCOMPLETE_RUNTIME']);self.client=runtime.Client(self.directory);self.client.call('hello')
            history=self.ended('printf ORIGINAL_INCOMPLETE_HISTORY')
            draft=self.client.call('draft.save',{'id':str(uuid.uuid4()),'project_id':self.project,'title':'Incomplete saved draft DEMO','provider':'Shell'})
            partial=self.partial();self.assertIn('unknown method',self.record(partial,error=True));before=self.snapshot();self.client.close()
        finally:runtime.BINARY=current
        self.client=runtime.Client(self.directory);self.client.call('hello');self.assertEqual(self.snapshot(),before)
        self.record(partial);after=self.snapshot();marker=self.annotation(partial);self.assertEqual(self.state(history['id']),history)
        self.assertIn(b'ORIGINAL_INCOMPLETE_HISTORY',self.output(history['id']));self.assertEqual(self.client.call('snapshot')['drafts'][0]['id'],draft['id']);self.client.close()
        try:
            runtime.BINARY=Path(os.environ['ATLAS_PREVIOUS_INCOMPLETE_RUNTIME']);self.client=runtime.Client(self.directory);self.client.call('hello')
            self.assertEqual(self.snapshot(),after);self.assertEqual(self.annotation(partial),marker);self.client.close()
        finally:runtime.BINARY=current
        self.client=runtime.Client(self.directory);self.client.call('hello');self.assertFalse(self.record(partial)['mutation_performed']);self.assertEqual(self.snapshot(),after)


if __name__=='__main__':unittest.main()
