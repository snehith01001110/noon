#!/usr/bin/env python3
"""Read-only recovery inspection: real Git, private data and literal fixture shells."""
import base64
import errno
import json
import os
from pathlib import Path
import shlex
import shutil
import sqlite3
import subprocess
import time
import unittest
import uuid
from contextlib import closing

import test_runtime as runtime
import test_workspace_ownership as ownership


class WorkspaceInspectionTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    iso = ownership.OwnershipTests.iso
    metadata = ownership.OwnershipTests.metadata
    write_state = ownership.OwnershipTests.write_state
    git_fault = ownership.OwnershipTests.git_fault

    def ended(self, command='printf recovery-retained'):
        session,_ = self.launch(command)
        return self.wait_state(session['id'], {'exited'})

    def binding(self, session):
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db, db:
            row = db.execute('SELECT value FROM metadata WHERE key=?', ('worktree_identity:'+session['id'],)).fetchone()
            return row[0] if row else None

    def set_binding(self, session, text):
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db, db:
            db.execute('UPDATE metadata SET value=? WHERE key=?', (text, 'worktree_identity:'+session['id']))

    def stable_records(self):
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db, db:
            return {table:db.execute('SELECT * FROM '+table+' ORDER BY 1').fetchall()
                    for table in ['sessions','metadata','events','output']}

    def inspect(self, session):
        records=self.stable_records()
        files={path:path.read_bytes() if path.exists() else None for path in
               [self.iso/'state.json',self.iso/'state.lock',self.repo/'.git/atlas-operation.lock']}
        answer=self.client.call('session.workspace.inspect', {'id':session['id']})
        self.assertFalse(answer['mutation_performed'])
        self.assertEqual(answer['session_id'],session['id'])
        self.assertEqual(self.stable_records(),records)
        for path,data in files.items():
            self.assertEqual(path.read_bytes() if path.exists() else None,data,str(path))
        return answer

    def test_new_historical_binding_survives_stop_restart_and_read_only_inspection(self):
        session=self.ended()
        text=self.binding(session);self.assertIsNotNone(text)
        self.assertIn('workspace_inspection_v1',self.client.call('hello')['capabilities'])
        proof=json.loads(text);self.assertEqual(proof['version'],1)
        self.assertEqual(proof['root']['path'],session['workspace'])
        self.assertEqual(proof['branch'],'refs/heads/'+session['branch'])
        for key in ['root','git_dir']:
            directory=Path(proof[key]['path']);stat=directory.stat()
            self.assertEqual((proof[key]['device'],proof[key]['inode']),(stat.st_dev,stat.st_ino))
        answer=self.inspect(session);self.assertEqual(answer['kind'],'retained')
        self.assertTrue(answer['filesystem_identity_verified']);self.assertTrue(answer['owned'])
        self.assertEqual(answer['base_commit'],session['base_commit'])
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.binding(session),text)
        self.assertEqual(self.inspect(session)['kind'],'retained')
        self.assertEqual(self.state(session['id']),session)
        self.assertIn(b'recovery-retained',self.output(session['id']))
        self.assertEqual(self.git('status','--porcelain'),'')

    def test_same_path_workspace_copy_is_not_new_historical_identity(self):
        session=self.ended();before=self.binding(session)
        workspace=Path(session['workspace']);retained=self.root/'retained-checkout'
        workspace.rename(retained);shutil.copytree(retained,workspace,symlinks=True)
        (workspace/'retain-sentinel').write_bytes(b'copied-user-work')
        answer=self.inspect(session)
        self.assertEqual(answer['kind'],'unavailable')
        self.assertIn('identity changed',answer['message'])
        self.assertEqual(self.binding(session),before)
        self.assertEqual((workspace/'retain-sentinel').read_bytes(),b'copied-user-work')
        self.assertTrue(retained.is_dir());self.assertEqual(self.state(session['id']),session)

    def test_same_path_git_admin_copy_is_not_new_historical_identity(self):
        session=self.ended();before=self.binding(session)
        admin=Path(json.loads(before)['git_dir']['path']);retained=self.root/'retained-git-admin'
        admin.rename(retained);shutil.copytree(retained,admin,symlinks=True)
        answer=self.inspect(session)
        self.assertEqual(answer['kind'],'unavailable');self.assertIn('identity changed',answer['message'])
        self.assertEqual(self.binding(session),before);self.assertTrue(retained.exists())
        self.assertEqual(self.git('status','--porcelain'),'')

    def test_corrupt_future_oversized_binding_is_retained(self):
        session=self.ended();original=json.loads(self.binding(session))
        future=dict(original,version=99)
        for text in ['broken','null','[]',json.dumps(future),json.dumps(dict(original,future_padding='x'*17000))]:
            self.set_binding(session,text)
            answer=self.inspect(session);self.assertEqual(answer['kind'],'unavailable',answer)
            self.assertEqual(self.binding(session),text)
            self.assertEqual(self.state(session['id']),session)

    def test_missing_state_home_or_checkout_is_not_recreated(self):
        session=self.ended();old=self.metadata();retained=self.root/'retained-state-home'
        self.iso.rename(retained)
        answer=self.inspect(session);self.assertEqual(answer['reason'],'iso_metadata_missing')
        self.assertFalse(self.iso.exists())
        retained.rename(self.iso)
        workspace=Path(session['workspace']);workspace.rename(self.root/'retained-absent-checkout')
        answer=self.inspect(session);self.assertEqual(answer['kind'],'unavailable')
        self.assertFalse(workspace.exists());self.assertEqual(self.metadata(),old)

    def test_invalid_iso_state_bytes_remain_exact(self):
        session=self.ended()
        for data in [b'broken',b'null',b'{"schema_version":99}',b' '* (1024*1024+1)]:
            (self.iso/'state.json').write_bytes(data)
            answer=self.inspect(session);self.assertEqual(answer['kind'],'unavailable')
            self.assertEqual((self.iso/'state.json').read_bytes(),data)
            self.assertEqual(self.state(session['id']),session)

    def test_symlink_state_or_target_never_changes_external_files(self):
        session=self.ended();state=self.iso/'state.json';saved=state.read_bytes()
        external=self.root/'external-state';external.write_bytes(saved);state.unlink();state.symlink_to(external)
        answer=self.inspect(session);self.assertEqual(answer['kind'],'unavailable')
        self.assertEqual(external.read_bytes(),saved);self.assertTrue(state.is_symlink())
        state.unlink();state.write_bytes(saved)
        workspace=Path(session['workspace']);retained=self.root/'retained-symlink-target'
        workspace.rename(retained);workspace.symlink_to(retained,target_is_directory=True)
        answer=self.inspect(session);self.assertEqual(answer['kind'],'unavailable')
        self.assertTrue(workspace.is_symlink());self.assertTrue((retained/'README.md').exists())

    def test_foreign_owner_base_or_git_unlock_never_gains_authority(self):
        session=self.ended();initial=self.metadata()
        for mutation in ['owner','base','unlock']:
            value=json.loads(json.dumps(initial));entry=value['active_worktrees'][session['branch']]
            if mutation=='owner':entry['atlas_owner']['project_id']=str(uuid.uuid4())
            if mutation=='base':entry['base_commit']=entry['atlas_owner']['base_commit']='a'*40
            if mutation=='unlock':self.git('worktree','unlock',session['workspace'])
            self.write_state(value);before=(self.iso/'state.json').read_bytes()
            answer=self.inspect(session);self.assertEqual(answer['kind'],'conflict',answer)
            self.assertEqual((self.iso/'state.json').read_bytes(),before)
            if mutation=='unlock':self.assertNotIn('locked',self.git('worktree','list','--porcelain'))

    def test_failed_partial_and_materialized_creating_are_only_reported(self):
        prefix=str(self.directory/'workspaces')
        partial='for arg in "$@"; do case "$arg" in '+shlex.quote(prefix)+'/*) mkdir -p "$arg"; printf partial > "$arg/retain-me";; esac; done\nexit 57'
        with self.git_fault(partial):
            session,_=self.launch();failed=self.wait_state(session['id'],{'failed'})
            self.assertEqual(self.inspect(failed)['kind'],'incomplete')
            self.assertEqual((Path(failed['workspace'])/'retain-me').read_bytes(),b'partial')
            self.assertEqual(self.metadata()['active_worktrees'][failed['branch']]['state'],'Creating')
        materialized='/usr/bin/git "$@" || exit $?\nprintf retained-temp > '+shlex.quote(str(self.iso/'state.json.tmp'))+'\nexit 0'
        with self.git_fault(materialized):
            session,_=self.launch();failed=self.wait_state(session['id'],{'failed'})
            answer=self.inspect(failed);self.assertEqual(answer['kind'],'materialized',answer)
            self.assertIsNone(self.binding(failed));self.assertIsNone(self.state(failed['id'])['base_commit'])
            self.assertEqual(answer['creation_base_commit'],self.git('rev-parse','HEAD'))
            self.assertEqual((self.iso/'state.json.tmp').read_bytes(),b'retained-temp')
            self.assertEqual(self.metadata()['active_worktrees'][failed['branch']]['state'],'Creating')

    def test_preparing_cancel_restart_does_not_adopt_or_restart(self):
        marker=self.root/'creating-worker-entered'
        with self.git_fault('printf entered > '+shlex.quote(str(marker))+'\nsleep 90\nexit 57'):
            session,_=self.launch();deadline=time.monotonic()+5
            while not marker.exists() and time.monotonic()<deadline:time.sleep(.02)
            self.assertTrue(marker.exists())
            self.assertEqual(self.client.call('session.workspace.inspect',{'id':session['id']})['kind'],'preparing')
            self.client.call('session.stop',{'id':session['id']});stopped=self.wait_state(session['id'],{'interrupted'})
            self.assertEqual(self.inspect(stopped)['kind'],'incomplete')
        after=self.metadata();self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.inspect(stopped)['kind'],'incomplete');self.assertEqual(self.metadata(),after)
        self.assertEqual(self.state(stopped['id'])['state'],'interrupted')
        self.assertFalse(Path(stopped['workspace']).exists())

    def test_project_replacement_is_refused_without_lock_or_state_writes(self):
        session=self.ended();retained=self.root/'retained-project'
        self.repo.rename(retained);shutil.copytree(retained,self.repo,symlinks=True)
        answer=self.inspect(session);self.assertEqual(answer['kind'],'unavailable')
        self.assertIn('identity changed',answer['message'])
        self.assertEqual(self.state(session['id']),session)

    def test_binding_persistence_failure_prevents_provider_and_baseline_commit(self):
        marker=self.root/'provider-invoked';program=self.root/'literal-fixture-provider'
        program.write_text('#!/bin/sh\nprintf invoked > '+shlex.quote(str(marker))+'\n');program.chmod(0o755)
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db, db:
            db.execute("CREATE TRIGGER refuse_binding BEFORE INSERT ON metadata WHEN NEW.key LIKE 'worktree_identity:%' BEGIN SELECT RAISE(ABORT,'fixture identity persistence failure'); END")
        started=self.client.call('session.start',dict(id=str(uuid.uuid4()),project_id=self.project,title='Persistence fixture',provider='Shell',program=str(program),args=[]))
        failed=self.wait_state(started['id'],{'failed'})
        self.assertFalse(marker.exists());self.assertIsNone(failed['base_commit']);self.assertIsNone(self.binding(failed))
        self.assertIn('persist workspace identity',failed['error'])
        self.assertTrue(Path(failed['workspace']).is_dir())
        self.assertEqual(self.metadata()['active_worktrees'][failed['branch']]['state'],'Locked')
        self.assertEqual(self.git('status','--porcelain'),'')

    def test_blocked_inspections_keep_live_input_stop_and_control_loop_available(self):
        session,_=self.launch('printf "RECOVERY_PID=%s\\n" "$$"; while IFS= read -r line; do printf "REPLY=%s\\n" "$line"; done')
        running=self.wait_state(session['id'],{'running'})
        deadline=time.monotonic()+3
        while b'RECOVERY_PID=' not in self.output(session['id']) and time.monotonic()<deadline:time.sleep(.02)
        pid=int(self.output(session['id']).split(b'RECOVERY_PID=')[1].split()[0])
        before=subprocess.check_output(['ps','-p',str(pid),'-o','pid=,lstart=,command='],text=True)
        config=self.repo/'.git/config';saved=self.repo/'.git/config.saved';config.rename(saved);os.mkfifo(config)
        try:
            for request_id in ['inspect-blocked-1','inspect-blocked-2']:
                self.client.process.stdin.write(json.dumps(dict(version=1,id=request_id,method='session.workspace.inspect',params={'id':session['id']})).encode()+b'\n')
            self.client.process.stdin.flush()
            deadline=time.monotonic()+3
            blocked=[]
            while time.monotonic()<deadline:
                rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                blocked=[row for row in rows if len(row.split(None,2))==3 and row.split(None,2)[1]==str(self.client.process.pid) and str(self.repo) in row and '--get-regexp' in row]
                if len(blocked)>=2:break
                time.sleep(.02)
            self.assertGreaterEqual(len(blocked),2,blocked)
            start=time.monotonic();self.client.call('hello');self.assertLess(time.monotonic()-start,2)
            self.assertIn('Two repository inspections',self.client.call('session.workspace.inspect',{'id':session['id']},error=True))
            self.client.call('session.input',{'id':session['id'],'data':base64.b64encode(b'held-through-inspection\n').decode()})
            deadline=time.monotonic()+2
            while b'REPLY=held-through-inspection' not in self.output(session['id']) and time.monotonic()<deadline:time.sleep(.02)
            self.assertEqual(self.output(session['id']).count(b'REPLY=held-through-inspection'),1)
            self.assertEqual(subprocess.check_output(['ps','-p',str(pid),'-o','pid=,lstart=,command='],text=True),before)
            start=time.monotonic();self.client.call('session.stop',{'id':session['id']});self.assertLess(time.monotonic()-start,2)
            self.wait_state(session['id'],{'stopped'})
        finally:
            fd=os.open(config,os.O_RDWR|os.O_NONBLOCK);config.unlink();saved.rename(config);os.close(fd)
            # Drain the two explicitly outstanding inspection answers before using
            # the ordinary sequential Client helper again.
            received=[self.client.messages.get(timeout=15) for _ in range(2)]
            self.assertEqual({r['id'] for r in received},{'inspect-blocked-1','inspect-blocked-2'})
        self.assertEqual(self.inspect(self.state(session['id']))['kind'],'retained')

    def archived(self, archive, legacy_kind):
        current=runtime.BINARY;self.client.close()
        try:
            runtime.BINARY=Path(archive);self.client=runtime.Client(self.directory);self.client.call('hello')
            session=self.ended();old=self.metadata()['active_worktrees'][session['branch']]
            self.client.close();runtime.BINARY=current;self.client=runtime.Client(self.directory);self.client.call('hello')
            answer=self.inspect(session);self.assertEqual(answer['kind'],'legacy');self.assertEqual(answer['reason'],legacy_kind)
            self.assertIsNone(self.binding(session));self.assertEqual(self.metadata()['active_worktrees'][session['branch']],old)
            new=self.ended();proof=self.binding(new);self.assertIsNotNone(proof)
            self.client.close();runtime.BINARY=Path(archive);self.client=runtime.Client(self.directory);self.client.call('hello')
            self.assertEqual(self.state(new['id']),new);self.assertEqual(self.binding(new),proof)
            self.assertIn(b'recovery-retained',self.output(new['id']))
            self.client.close()
        finally:
            runtime.BINARY=current
        self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.binding(new),proof);self.assertEqual(self.inspect(new)['kind'],'retained')
        self.assertEqual(self.metadata()['active_worktrees'][session['branch']],old)

    def test_owner_changed_during_inspection_is_not_reported_verified(self):
        session=self.ended();proof=json.loads(self.binding(session))
        self.git('config','extensions.worktreeConfig','true')
        config=Path(proof['git_dir']['path'])/'config.worktree';os.mkfifo(config)
        try:
            self.client.process.stdin.write(json.dumps(dict(version=1,id='changing-inspection',method='session.workspace.inspect',params={'id':session['id']})).encode()+b'\n')
            self.client.process.stdin.flush();deadline=time.monotonic()+3;blocked=[]
            while time.monotonic()<deadline:
                rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                blocked=[r for r in rows if len(r.split(None,2))==3 and r.split(None,2)[1]==str(self.client.process.pid) and session['workspace'] in r and '--get-regexp' in r]
                if blocked:break
                time.sleep(.02)
            self.assertTrue(blocked,blocked)
            metadata=self.metadata();del metadata['active_worktrees'][session['branch']]['atlas_owner']
            changed=self.write_state(metadata);records=self.stable_records()
        finally:
            fd=os.open(config,os.O_RDWR|os.O_NONBLOCK);config.unlink();os.close(fd)
        response=self.client.messages.get(timeout=15);self.assertEqual(response['id'],'changing-inspection')
        self.assertNotIn('error',response);answer=response['result']
        self.assertEqual(answer['kind'],'unavailable',answer);self.assertEqual(answer['reason'],'evidence_changed')
        self.assertFalse(answer['filesystem_identity_verified']);self.assertFalse(answer['mutation_performed'])
        self.assertEqual((self.iso/'state.json').read_bytes(),changed);self.assertEqual(self.stable_records(),records)

    def test_workspace_replaced_after_historical_validation_is_not_recaptured(self):
        # An actual Git config FIFO holds the later root diagnostic after the
        # original workspace validation. The unchanged control must still pass.
        for replace in [None, 'root', 'git_dir']:
            session=self.ended();proof=self.binding(session)
            workspace=Path(session['workspace'])
            target=Path(json.loads(proof)[replace]['path']) if replace else workspace
            original=target.stat().st_ino
            retained=self.root/('retained-during-'+session['id'])
            records=self.stable_records();metadata=(self.iso/'state.json').read_bytes()
            config=self.repo/'.git/config';saved=config.read_bytes();config.unlink();os.mkfifo(config)
            changed=False;root_configs=0;seen=set()
            try:
                self.client.process.stdin.write(json.dumps(dict(version=1,id='replacing-inspection',method='session.workspace.inspect',params={'id':session['id']})).encode()+b'\n')
                self.client.process.stdin.flush();deadline=time.monotonic()+9
                while time.monotonic()<deadline:
                    if not self.client.messages.empty():break
                    rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                    for row in rows:
                        fields=row.split(None,2)
                        if len(fields)!=3 or fields[1]!=str(self.client.process.pid) or '/usr/bin/git' not in fields[2]:continue
                        pid=int(fields[0]);command=fields[2]
                        if pid not in seen:
                            seen.add(pid)
                            if ' -C '+str(self.repo)+' config ' in command and '--get-regexp' in command:
                                root_configs+=1
                                if root_configs==4 and replace:
                                    target.rename(retained);shutil.copytree(retained,target,symlinks=True)
                                    (target/'retain-copied-work').write_bytes(b'retain replacement')
                                    changed=True
                        try:fd=os.open(config,os.O_WRONLY|os.O_NONBLOCK)
                        except OSError as error:
                            if error.errno not in [errno.ENXIO,errno.EAGAIN]:raise
                        else:
                            # The Git that opened it can be gone before the write: the next one reads it.
                            try:os.write(fd,saved)
                            except BrokenPipeError:pass
                            finally:os.close(fd)
                    time.sleep(.002)
            finally:
                fd=os.open(config,os.O_RDWR|os.O_NONBLOCK);config.unlink();config.write_bytes(saved);os.close(fd)
            response=self.client.messages.get(timeout=12);self.assertEqual(response['id'],'replacing-inspection')
            self.assertNotIn('error',response);answer=response['result']
            self.assertGreaterEqual(root_configs,4)
            if replace:
                self.assertTrue(changed);self.assertNotEqual(target.stat().st_ino,original)
                self.assertEqual(retained.stat().st_ino,original)
                self.assertEqual(answer['kind'],'unavailable',answer)
                self.assertFalse(answer['filesystem_identity_verified'])
                self.assertIn('identity changed',answer['message'])
                self.assertEqual((target/'retain-copied-work').read_bytes(),b'retain replacement')
            else:self.assertEqual(answer['kind'],'retained',answer)
            self.assertFalse(answer['mutation_performed'])
            self.assertEqual(self.binding(session),proof);self.assertEqual(self.state(session['id']),session)
            self.assertEqual(self.stable_records(),records);self.assertEqual((self.iso/'state.json').read_bytes(),metadata)

    @unittest.skipUnless(os.environ.get('ATLAS_PREVIOUS_WORKTREE_RUNTIME'),'actual reviewed B3 archive required')
    def test_actual_b3_upgrade_and_downgrade_preserves_missing_and_new_proofs(self):
        self.archived(os.environ['ATLAS_PREVIOUS_WORKTREE_RUNTIME'],'worktree_binding_missing')

    @unittest.skipUnless(os.environ.get('ATLAS_PREVIOUS_OWNERSHIP_RUNTIME'),'actual reviewed B5 archive required')
    def test_actual_pre_owner_upgrade_and_downgrade_never_adopts(self):
        self.archived(os.environ['ATLAS_PREVIOUS_OWNERSHIP_RUNTIME'],'owner_missing')

    def test_read_only_request_rejects_mutation_flags(self):
        session=self.ended();before=self.stable_records()
        self.assertIn('unknown field',self.client.call('session.workspace.inspect',{'id':session['id'],'adopt':True},error=True))
        self.assertEqual(self.stable_records(),before)
        self.assertEqual(self.inspect(session)['kind'],'retained')


if __name__=='__main__':
    unittest.main()
