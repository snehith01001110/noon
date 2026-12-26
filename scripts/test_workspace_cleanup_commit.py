#!/usr/bin/env python3
"""Confirmed deletion only in disposable original owned Git workspaces."""
from contextlib import closing
import base64, fcntl, hashlib, json, os, sqlite3, time, unittest, uuid
from pathlib import Path
import test_runtime as runtime
import test_workspace_cleanup_preview as preview

class CleanupCommitTests(unittest.TestCase):
    setUp=preview.CleanupPreviewTests.setUp
    tearDown=preview.CleanupPreviewTests.tearDown
    ended=preview.CleanupPreviewTests.ended
    launch=preview.CleanupPreviewTests.launch
    state=preview.CleanupPreviewTests.state
    wait_state=preview.CleanupPreviewTests.wait_state
    git=preview.CleanupPreviewTests.git
    wgit=preview.CleanupPreviewTests.wgit
    iso=preview.CleanupPreviewTests.iso
    protected=preview.CleanupPreviewTests.protected
    output=preview.CleanupPreviewTests.output
    def request_for(self,s):
        a=self.client.call('session.workspace.cleanup.preview',{'id':s['id'],'target_ref':'refs/heads/main'})
        self.assertTrue(a['eligible'],a)
        return dict(version=2,request_id=str(uuid.uuid4()),confirmed=True,session_id=s['id'],workspace=s['workspace'],branch=s['branch'],base_commit=s['base_commit'],expected_head=a['workspace_head'],target_ref=a['target_ref'],expected_target=a['target_commit'])
    def call_commit(self,r,closed=True,error=False):
        self.client.counter+=1
        self.client.process.stdin.write(json.dumps(dict(version=1,id=str(self.client.counter),method='session.workspace.cleanup.commit',params={'request':r,'external_writers_closed':closed})).encode()+b'\n');self.client.process.stdin.flush()
        answer=self.client.messages.get(timeout=runtime.PATIENCE*2)
        self.assertIsNotNone(answer);self.assertEqual(answer['id'],str(self.client.counter))
        if error:self.assertIn('error',answer);return answer['error']['message']
        self.assertNotIn('error',answer,answer);return answer['result']
    def records(self):
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
            return {t:db.execute('SELECT * FROM '+t+' ORDER BY 1').fetchall() for t in ['sessions','projects','events','drafts','output','integrations']}
    def test_late_git_index_or_operation_change_before_effects_retains_workspace(self):
        for changed_name in ['index.lock', 'MERGE_HEAD', 'index']:
            with self.subTest(changed_name=changed_name):
                s=self.ended();r=self.request_for(s);before=self.records()
                refs=self.git('show-ref');iso=(self.iso/'state.json').read_bytes()
                gitdir=Path(self.wgit(s,'rev-parse','--absolute-git-dir'))
                workspace=Path(s['workspace']);original=(workspace/'README.md').read_bytes()
                with (self.repo/'.git/atlas-operation.lock').open('rb') as lock:
                    fcntl.flock(lock,fcntl.LOCK_EX)
                    self.client.counter+=1;request_id=str(self.client.counter)
                    self.client.process.stdin.write(json.dumps(dict(version=1,id=request_id,method='session.workspace.cleanup.commit',params={'request':r,'external_writers_closed':True})).encode()+b'\n');self.client.process.stdin.flush()
                    time.sleep(.8)
                    (gitdir/changed_name).write_bytes(b'changed after fresh eligibility')
                    fcntl.flock(lock,fcntl.LOCK_UN)
                answer=self.client.messages.get(timeout=runtime.PATIENCE*2)
                self.assertEqual(answer['id'],request_id);self.assertIn('error',answer,answer)
                self.assertEqual((workspace/'README.md').read_bytes(),original)
                self.assertTrue((workspace/'.git').exists())
                self.assertEqual(self.records(),before);self.assertEqual(self.git('show-ref'),refs)
                self.assertEqual((self.iso/'state.json').read_bytes(),iso)
    def test_confirmed_workspace_goes_with_its_branch_and_history_stays(self):
        s=self.ended('printf CLEANUP_PRESERVED_HISTORY');r=self.request_for(s)
        before=self.records();source=Path(self.repo/'README.md').read_bytes()
        # An app from before CL1 agreed to the files going, not the branch.
        self.assertIn('older version',self.call_commit(dict(r,version=1),error=True));self.assertTrue(Path(s['workspace']).exists())
        answer=self.call_commit(r);self.assertEqual(answer['kind'],'removed');self.assertGreater(answer['removed_file_bytes'],0);self.assertFalse(Path(s['workspace']).exists())
        self.assertEqual(self.records(),before);self.assertEqual(Path(self.repo/'README.md').read_bytes(),source)
        self.assertNotIn(s['id'],self.git('show-ref')+self.git('worktree','list','--porcelain')+''.join(p.read_text() for p in self.iso.glob('state.json')))
        again=self.call_commit(r);self.assertFalse(again['mutation_performed']);self.assertEqual(again['kind'],'completed')
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.client.call('session.workspace.cleanup.status',{'id':s['id']})['kind'],'removed');self.assertEqual(self.records(),before)
    def test_git_lfs_content_whose_object_is_stored_is_removed_and_the_object_kept(self):
        # LF2: the workspace holds Git LFS content in place of its pointer.
        content=b'weights\n'*8192;oid=hashlib.sha256(content).hexdigest()
        pointer=('version https://git-lfs.github.com/spec/v1\noid sha256:%s\nsize %d\n'%(oid,len(content))).encode()
        (self.repo/'.gitattributes').write_text('*.bin filter=lfs -text\n');(self.repo/'model.bin').write_bytes(pointer)
        self.git('add','.gitattributes','model.bin');self.git('commit','-qm','lfs')
        stored=self.repo/'.git/lfs/objects'/oid[:2]/oid[2:4]/oid;stored.parent.mkdir(parents=True);stored.write_bytes(content)
        s=self.ended();Path(s['workspace'],'model.bin').write_bytes(content);r=self.request_for(s)
        answer=self.call_commit(r);self.assertEqual(answer['kind'],'removed');self.assertFalse(Path(s['workspace']).exists())
        self.assertEqual(stored.read_bytes(),content);self.assertEqual((self.repo/'model.bin').read_bytes(),pointer)
        # Content the repository's Git LFS storage doesn't hold is work: this is its only copy.
        s=self.ended();Path(s['workspace'],'model.bin').write_bytes(content);r=self.request_for(s);stored.unlink()
        self.assertIn('uncommitted',self.call_commit(r,error=True));self.assertEqual(Path(s['workspace'],'model.bin').read_bytes(),content)
        stored.write_bytes(b'x'+content[1:]);self.assertIn('uncommitted',self.call_commit(r,error=True))
        stored.write_bytes(content);os.chmod(Path(s['workspace'],'model.bin'),0o755);self.assertIn('uncommitted',self.call_commit(r,error=True))
        os.chmod(Path(s['workspace'],'model.bin'),0o644);self.assertEqual(self.call_commit(r)['kind'],'removed')

    def test_missing_confirmation_external_writer_ack_or_changed_request_never_removes_files(self):
        s=self.ended();r=self.request_for(s);before=self.protected()
        self.assertIn('Close external',self.call_commit(r,closed=False,error=True));self.assertEqual(self.protected(),before)
        bad=dict(r,confirmed=False);self.assertIn('invalid',self.call_commit(bad,error=True));self.assertEqual(self.protected(),before)
        bad=dict(r,expected_head='a'*40);self.assertIn('refresh',self.call_commit(bad,error=True).lower());self.assertEqual(self.protected(),before)
    def test_changed_and_unmerged_work_is_kept(self):
        s=self.ended();r=self.request_for(s);p=Path(s['workspace'])
        (p/'notes.txt').write_bytes(b'unsaved');before=self.protected()
        self.assertIn('Kept',self.call_commit(r,error=True));self.assertEqual(self.protected(),before);(p/'notes.txt').unlink()
        (p/'README.md').write_bytes(b'unsaved');before=self.protected();self.assertIn('Kept',self.call_commit(r,error=True));self.assertEqual(self.protected(),before)
        self.wgit(s,'add','README.md');self.wgit(s,'commit','-qm','unmerged');before=self.protected();self.assertIn('Kept',self.call_commit(r,error=True));self.assertEqual(self.protected(),before)
        r['expected_head']=self.wgit(s,'rev-parse','HEAD');self.assertIn('not merged',self.call_commit(r,error=True));self.assertEqual(self.protected(),before)
    def test_active_task_refused_and_removed_chat_workspace_still_cleanup_eligible(self):
        live,_=self.launch('sleep 60');self.wait_state(live['id'],{'running'})
        ended=self.ended();r=self.request_for(ended);bad=dict(r,session_id=live['id'],workspace=live['workspace'],branch=live['branch']);before=self.protected()
        self.assertIn('Stop',self.call_commit(bad,error=True));self.assertEqual(self.protected(),before)
        self.client.call('session.archive',{'id':ended['id'],'archived':True});self.assertTrue(self.state(ended['id'])['archived'])
        answer=self.call_commit(r);self.assertEqual(answer['kind'],'removed');self.assertEqual(self.state(live['id'])['state'],'running')
        # The user had removed the task: its record goes with its workspace.
        self.assertNotIn(ended['id'],[x['id'] for x in self.client.call('snapshot')['sessions']])
        self.client.call('session.stop',{'id':live['id']});self.wait_state(live['id'],{'stopped'})

    def test_nothing_goes_before_it_is_recorded(self):
        s=self.ended();r=self.request_for(s);before=self.protected()
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db,db:
            db.execute("CREATE TRIGGER deny_cleanup BEFORE INSERT ON metadata BEGIN SELECT RAISE(ABORT, 'fixture denied'); END")
        self.assertTrue(self.call_commit(r,error=True));self.assertTrue(Path(s['workspace'],'README.md').exists())
        self.assertEqual(self.client.call('session.workspace.cleanup.status',{'id':s['id']})['kind'],'not_requested')
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db,db:db.execute('DROP TRIGGER deny_cleanup')
        self.assertEqual(self.protected(),before);self.assertEqual(self.call_commit(r)['kind'],'removed')
    def test_sigkill_during_deletion_is_finished_or_undone_after_a_restart(self):
        for moment in ('checking-',''):
            with self.subTest(moment=moment):self.killed(moment)

    def killed(self,moment):
        for i in range(4000):(self.repo/('file-%04d'%i)).write_bytes(b'saved'+moment.encode())
        self.git('add','.');self.git('commit','-qm','large cleanup fixture')
        s=self.ended();r=self.request_for(s);before=self.records();trash=self.directory/'removing'
        self.client.counter+=1
        self.client.process.stdin.write(json.dumps(dict(version=1,id=str(self.client.counter),method='session.workspace.cleanup.commit',params={'request':r,'external_writers_closed':True})).encode()+b'\n');self.client.process.stdin.flush()
        deadline=time.monotonic()+25
        while not (trash/(moment+s['id'])).exists() and time.monotonic()<deadline:time.sleep(.0005)
        self.client.process.kill();self.client.process.wait(timeout=5);self.client.close()
        self.assertTrue(trash.exists(),'the deletion was over before the kill')
        if (trash/('checking-'+s['id'])).exists():  # nothing was decided yet: it is whole again
            self.client=runtime.Client(self.directory);self.client.call('hello');self.assertFalse(trash.exists())
            self.assertEqual(self.client.call('session.workspace.cleanup.status',{'id':s['id']})['kind'],'not_requested')
            self.assertEqual(self.wgit(s,'status','--porcelain'),'');self.assertEqual(self.call_commit(self.request_for(s))['kind'],'removed');return
        self.client=runtime.Client(self.directory);self.client.call('hello');deadline=time.monotonic()+25
        while time.monotonic()<deadline and (trash.exists() or self.client.call('session.workspace.cleanup.status',{'id':s['id']})['kind']!='removed'):time.sleep(.05)
        self.assertFalse(trash.exists());self.assertEqual(self.client.call('session.workspace.cleanup.status',{'id':s['id']})['kind'],'removed')
        self.assertNotIn(s['id'],self.git('show-ref')+self.git('worktree','list','--porcelain')+''.join(p.read_text() for p in self.iso.glob('state.json')))
        self.assertEqual(self.records(),before);self.git('fsck','--no-progress')

    def test_blocked_cleanup_keeps_input_stop_and_shutdown_responsive_without_effects(self):
        s=self.ended();r=self.request_for(s)
        live,_=self.launch('stty -echo; read value; printf "reply:%s\\n" "$value"; sleep 60');self.wait_state(live['id'],{'running'})
        config=self.repo/'.git/config';saved=config.read_bytes();config.unlink();os.mkfifo(config)
        process=self.client.process
        try:
            process.stdin.write(json.dumps(dict(version=1,id='blocked-cleanup',method='session.workspace.cleanup.commit',params={'request':r,'external_writers_closed':True})).encode()+b'\n');process.stdin.flush()
            time.sleep(.2)
            began=time.monotonic();self.client.call('session.input',{'id':live['id'],'data':base64.b64encode(b'answer\n').decode()})
            deadline=time.monotonic()+4
            while b'reply:answer' not in self.output(live['id']) and time.monotonic()<deadline:time.sleep(.02)
            self.assertIn(b'reply:answer',self.output(live['id']));self.client.call('session.stop',{'id':live['id']});self.wait_state(live['id'],{'stopped'})
            self.assertLess(time.monotonic()-began,5)
            self.client.call('shutdown');process.wait(timeout=5)
            self.assertEqual(process.returncode,0);self.assertTrue(Path(s['workspace'],'README.md').exists())
            with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
                self.assertIsNone(db.execute('SELECT value FROM metadata WHERE key=?',('workspace_cleanup:'+s['id'],)).fetchone())
        finally:
            fd=os.open(config,os.O_RDWR|os.O_NONBLOCK);config.unlink();config.write_bytes(saved);os.close(fd)

if __name__=='__main__':
    suite=unittest.defaultTestLoader.loadTestsFromTestCase(CleanupCommitTests)
    result=unittest.TextTestRunner(verbosity=2).run(suite)
    raise SystemExit(not result.wasSuccessful())
