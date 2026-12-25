#!/usr/bin/env python3
"""CL1 full-trace cleanup (request version 2) in disposable Git repositories.

Ignored build output and litter go with the workspace; afterwards the task's
worktree registration, ISO entry and merged branch are removed. Work, other
repositories' files and session history never are.
"""
from contextlib import closing
import json, os, shutil, sqlite3, subprocess, time, unittest, uuid
from pathlib import Path
import test_runtime as runtime
import test_workspace_cleanup_commit as commit
import test_workspace_cleanup_preview as preview

class FullCleanupTests(unittest.TestCase):
    setUp=preview.CleanupPreviewTests.setUp
    tearDown=preview.CleanupPreviewTests.tearDown
    ended=preview.CleanupPreviewTests.ended
    launch=preview.CleanupPreviewTests.launch
    state=preview.CleanupPreviewTests.state
    wait_state=preview.CleanupPreviewTests.wait_state
    git=preview.CleanupPreviewTests.git
    wgit=preview.CleanupPreviewTests.wgit
    iso=preview.CleanupPreviewTests.iso
    output=preview.CleanupPreviewTests.output
    call_commit=commit.CleanupCommitTests.call_commit
    records=commit.CleanupCommitTests.records

    def request_for(self,s,target=None):
        params={'id':s['id']}
        if target:params['target_ref']=target
        a=self.client.call('session.workspace.cleanup.preview',params)
        self.assertTrue(a['eligible'],a)
        return a,dict(version=2,request_id=str(uuid.uuid4()),confirmed=True,session_id=s['id'],workspace=s['workspace'],branch=s['branch'],base_commit=s['base_commit'],expected_head=a['workspace_head'],target_ref=a['target_ref'],expected_target=a['target_commit'])

    def entry(self,s):
        state=self.iso/'state.json'  # gone with the last workspace (NL7)
        return json.loads(state.read_bytes())['active_worktrees'].get(s['branch']) if state.exists() else None

    def build_output(self,p,files=200):
        (self.repo/'.git/info/exclude').write_text('build/\n*.log\n')
        out=p/'build/obj/deep';out.mkdir(parents=True)
        for i in range(files):(out/('f%05d.o'%i)).write_bytes(b'x'*100)
        (p/'build/run.log').write_text('log');(p/'debug.log').write_text('log')
        (p/'.DS_Store').write_bytes(b'finder');(p/'empty/inner').mkdir(parents=True)

    def test_full_cleanup_removes_build_output_registration_iso_entry_and_merged_branch(self):
        s=self.ended('printf FULL_CLEANUP_HISTORY');p=Path(s['workspace']);self.build_output(p)
        outside=self.root/'outside';outside.mkdir();(outside/'keep').write_text('keep')
        os.symlink(outside,p/'build/link');os.link(outside/'keep',p/'build/hard')
        locked=p/'build/readonly';locked.mkdir();(locked/'file').write_text('x');os.chmod(locked,0o500)
        # Xcode's clone of a package in the build folder goes with it.
        package=p/'build/DerivedData/SourcePackages/checkouts/pkg';package.mkdir(parents=True)
        subprocess.run(['/usr/bin/git','init','-q',str(package)],check=True);(package/'Package.swift').write_text('// pkg')
        a,r=self.request_for(s)
        self.assertEqual(a['target_ref'],'refs/heads/main');self.assertEqual(a['target_source'],'checked_out')
        self.assertIn('build',{e['path'] for e in a['disposable']});self.assertGreater(a['disposable_bytes'],0)
        before=self.records();source=(self.repo/'README.md').read_bytes()
        self.assertIn(s['workspace'],self.git('worktree','list','--porcelain'))
        answer=self.call_commit(r)
        self.assertEqual(answer['kind'],'removed',answer)
        self.assertFalse(p.exists())
        self.assertNotIn(s['workspace'],self.git('worktree','list','--porcelain'))
        self.assertNotIn(s['branch'],self.git('branch','--list','atlas/*'))
        self.assertFalse((self.repo/'.git/worktrees'/Path(s['workspace']).name).exists())
        self.assertIsNone(self.entry(s))
        self.assertEqual((outside/'keep').read_text(),'keep')
        self.assertEqual((self.repo/'README.md').read_bytes(),source);self.assertEqual(self.records(),before)
        status=self.client.call('session.workspace.cleanup.status',{'id':s['id']})
        self.assertEqual(status['kind'],'removed');self.assertIn('branch',status['message'])
        again=self.call_commit(r);self.assertFalse(again['mutation_performed']);self.assertEqual(again['kind'],'completed')
        self.assertIn(b'FULL_CLEANUP_HISTORY',self.output(s['id']))
        self.git('fsck','--no-progress')

    def test_tracked_links_go_and_what_they_name_stays(self):
        outside=self.root/'outside';outside.mkdir();(outside/'keep').write_text('keep')
        os.symlink(outside,self.repo/'folder');os.symlink(outside/'keep',self.repo/'file')
        self.git('add','folder','file');self.git('commit','-qm','links')
        s=self.ended();_,r=self.request_for(s);answer=self.call_commit(r)
        self.assertEqual(answer['kind'],'removed',answer);self.assertFalse(Path(s['workspace']).exists())
        self.assertEqual((outside/'keep').read_text(),'keep');self.assertTrue((self.repo/'folder').is_symlink())

    def test_branch_checked_out_elsewhere_is_kept_and_the_rest_removed(self):
        s=self.ended();a,r=self.request_for(s)
        other=self.root/'other';self.git('worktree','add','-q','--force',str(other),s['branch'])
        answer=self.call_commit(r);self.assertEqual(answer['kind'],'removed')
        self.assertIn('checked out',answer['message'])
        self.assertIn(s['branch'],self.git('branch','--list','atlas/*'));self.assertTrue((other/'README.md').exists())
        self.assertNotIn(s['workspace'],self.git('worktree','list','--porcelain'));self.assertIsNone(self.entry(s))
        self.git('worktree','remove',str(other))

    def test_work_still_refuses_and_nothing_is_removed(self):
        s=self.ended();p=Path(s['workspace']);self.build_output(p,files=5)
        (p/'notes.md').write_text('unsaved');a=self.client.call('session.workspace.cleanup.preview',{'id':s['id']})
        self.assertEqual(a['reason'],'workspace_dirty');(p/'notes.md').unlink()
        _,r=self.request_for(s);(p/'notes.md').write_text('unsaved after confirmation')
        refs=self.git('show-ref');iso=(self.iso/'state.json').read_bytes()
        self.assertIn('uncommitted',self.call_commit(r,error=True))
        self.assertEqual((p/'notes.md').read_text(),'unsaved after confirmation');self.assertTrue((p/'build/run.log').exists())
        self.assertEqual(self.git('show-ref'),refs);self.assertEqual((self.iso/'state.json').read_bytes(),iso)
        (p/'notes.md').unlink();self.wgit(s,'commit','-q','--allow-empty','-m','unmerged')
        a=self.client.call('session.workspace.cleanup.preview',{'id':s['id']});self.assertEqual(a['reason'],'unmerged_commits')

    def test_bookkeeping_that_failed_is_reported_and_finished_by_itself(self):
        s=self.ended();_,r=self.request_for(s)
        os.chmod(self.iso,0o500)
        try:
            self.assertIn('finishes the rest by itself',self.call_commit(r,error=True))
        finally:
            os.chmod(self.iso,0o700)
        self.assertFalse(Path(s['workspace']).exists());self.assertIsNotNone(self.entry(s))
        status=self.client.call('session.workspace.cleanup.status',{'id':s['id']});self.assertEqual(status['kind'],'finishing',status)
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        until=time.monotonic()+20
        while time.monotonic()<until and self.client.call('session.workspace.cleanup.status',{'id':s['id']})['kind']!='removed':time.sleep(.05)
        self.assertEqual(self.client.call('session.workspace.cleanup.status',{'id':s['id']})['kind'],'removed')
        self.assertIsNone(self.entry(s));self.assertNotIn(s['branch'],self.git('branch','--list','atlas/*'))

    def test_twenty_thousand_ignored_files_are_removed_promptly(self):
        s=self.ended();p=Path(s['workspace']);(self.repo/'.git/info/exclude').write_text('target/\n')
        for d in range(100):
            folder=p/'target'/('d%03d'%d);folder.mkdir(parents=True)
            for i in range(200):(folder/('%03d'%i)).write_bytes(b'y'*10)
        a,r=self.request_for(s);self.assertEqual(a['disposable'][0]['entries'],20100)
        began=time.monotonic();answer=self.call_commit(r);elapsed=time.monotonic()-began
        self.assertEqual(answer['kind'],'removed');self.assertFalse(p.exists());self.assertLess(elapsed,30)

    def test_a_tasks_own_branch_is_never_its_target_and_unmerged_work_keeps_its_branch(self):
        s=self.ended();p=Path(s['workspace']);(p/'work.md').write_text('unmerged');self.wgit(s,'add','work.md');self.wgit(s,'commit','-qm','unmerged work')
        head=self.wgit(s,'rev-parse','HEAD')
        a=self.client.call('session.workspace.cleanup.preview',{'id':s['id']});self.assertEqual(a['reason'],'unmerged_commits')
        own='refs/heads/'+s['branch']
        a=self.client.call('session.workspace.cleanup.preview',{'id':s['id'],'target_ref':own});self.assertEqual(a['reason'],'target_invalid',a)
        r=dict(version=2,request_id=str(uuid.uuid4()),confirmed=True,session_id=s['id'],workspace=s['workspace'],branch=s['branch'],
               base_commit=s['base_commit'],expected_head=head,target_ref=own,expected_target=head)
        self.assertIn('invalid',self.call_commit(r,error=True))
        self.assertTrue((p/'work.md').exists());self.assertIn(s['branch'],self.git('branch','--contains',head))

    def test_five_thousand_tracked_files_are_removed_within_the_budget(self):
        for d in range(50):
            folder=self.repo/'src'/('m%02d'%d);folder.mkdir(parents=True)
            for i in range(100):(folder/('f%03d.txt'%i)).write_text('tracked %d %d\n'%(d,i))
        self.git('add','.');self.git('commit','-qm','five thousand files')
        s=self.ended();a,r=self.request_for(s)
        began=time.monotonic();answer=self.call_commit(r);elapsed=time.monotonic()-began
        self.assertEqual(answer['kind'],'removed',answer);self.assertFalse(Path(s['workspace']).exists())
        self.assertLess(elapsed,60)
        print(f'\n5,000 tracked files removed in {elapsed:.1f} s',end=' ')

    def test_a_cleaned_tasks_history_can_be_deleted_for_good_and_only_then(self):
        s=self.ended('printf DELETE_ME');other=self.ended('printf KEEP_ME')
        self.assertIn('session_delete_v1',self.client.call('hello')['capabilities'])
        self.assertIn('Clean up',self.client.call('session.delete',{'id':s['id']},error=True))
        _,r=self.request_for(s);self.assertEqual(self.call_commit(r)['kind'],'removed')
        self.client.call('session.delete',{'id':s['id']})
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
            for table in ['sessions','events','output','activity','integrations']:
                column='id' if table=='sessions' else 'session_id'
                self.assertEqual(db.execute(f'SELECT count(*) FROM {table} WHERE {column}=?',(s['id'],)).fetchone()[0],0,table)
            self.assertEqual(db.execute("SELECT count(*) FROM metadata WHERE key LIKE '%'||?",(s['id'],)).fetchone()[0],0)
        self.assertNotIn(s['id'],[x['id'] for x in self.client.call('snapshot')['sessions']])
        self.assertIn(b'KEEP_ME',self.output(other['id']))
        # The last task of a removed project takes the project record with it.
        self.client.call('project.remove',{'id':self.project})
        _,r=self.request_for(other);self.assertEqual(self.call_commit(r)['kind'],'removed')
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
            self.assertEqual(db.execute('SELECT count(*) FROM projects').fetchone()[0],0)
            self.assertEqual(db.execute("SELECT count(*) FROM metadata WHERE key LIKE '%'||?",(self.project,)).fetchone()[0],0)
        self.assertEqual(self.bookkeeping(),[])

    def test_erase_refuses_while_work_is_kept_then_takes_atlas_out_of_every_repository(self):
        self.assertIn('atlas_erase_v1',self.client.call('hello')['capabilities'])
        live,_=self.launch('sleep 60');self.wait_state(live['id'],{'running'})
        self.assertIn('Stop running tasks',self.client.call('atlas.erase',{},error=True))
        self.client.call('session.stop',{'id':live['id']});self.wait_state(live['id'],{'stopped'})
        kept=self.ended();(Path(kept['workspace'])/'notes.md').write_text('unsaved')
        refs=self.git('show-ref');before=self.bookkeeping()
        answer=self.client.call('atlas.erase',{})
        self.assertFalse(answer['erased']);self.assertEqual({b['id'] for b in answer['blocking']},{live['id'],kept['id']})
        self.assertEqual(self.git('show-ref'),refs);self.assertEqual(self.bookkeeping(),before)
        (Path(kept['workspace'])/'notes.md').unlink()
        for s in (self.state(live['id']),kept):
            _,r=self.request_for(s);self.assertEqual(self.call_commit(r)['kind'],'removed')
        answer=self.client.call('atlas.erase',{});self.assertTrue(answer['erased'],answer);self.assertEqual(answer['repositories_kept'],[])
        self.assertEqual(self.bookkeeping(),[]);self.assertEqual(self.git('branch','--list','atlas/*'),'')
        self.assertEqual(self.git('worktree','list','--porcelain').count('worktree '),1)
        self.assertEqual((self.repo/'README.md').read_text(),'fixture\n')

    def test_deleting_history_takes_the_tasks_draft_and_then_its_removed_project(self):
        draft={'id':str(uuid.uuid4()),'project_id':self.project,'title':'Drafted task','provider':'Shell'}
        self.client.call('draft.save',draft)
        started=self.client.call('session.start',dict(id=str(uuid.uuid4()),project_id=self.project,title='Drafted task',
            provider='Shell',program='/bin/sh',args=['-c','printf X'],draft_id=draft['id']))
        s=self.wait_state(started['id'],{'exited'});self.assertEqual(s['draft_id'],draft['id'])
        _,r=self.request_for(s);self.assertEqual(self.call_commit(r)['kind'],'removed')
        self.client.call('project.remove',{'id':self.project})
        self.client.call('session.delete',{'id':s['id']})
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
            self.assertEqual(db.execute('SELECT count(*) FROM drafts').fetchone()[0],0)
            self.assertEqual(db.execute('SELECT count(*) FROM projects').fetchone()[0],0)
            self.assertEqual(db.execute("SELECT count(*) FROM metadata WHERE key LIKE 'draft_%' OR key LIKE '%'||?",(self.project,)).fetchone()[0],0)

    def test_erase_removes_history_for_a_workspace_freed_earlier(self):
        task = self.ended()
        _, request = self.request_for(task)
        self.assertEqual(self.call_commit(request)['kind'], 'removed')
        codex = self.root / 'codex-profile'
        sessions = codex / 'archived_sessions'
        sessions.mkdir(parents=True)
        owned = sessions / f"rollout-{uuid.uuid4()}.jsonl"
        other = sessions / f"rollout-{uuid.uuid4()}.jsonl"
        for path, workspace in [(owned, task['workspace']), (other, task['workspace'] + '-elsewhere')]:
            path.write_text(json.dumps({'type': 'session_meta', 'payload': {'cwd': workspace}}) + '\n')
        self.client.close()
        self.client = runtime.Client(self.directory, env=dict(os.environ, CODEX_HOME=str(codex),
            CLAUDE_CONFIG_DIR=str(self.root / 'claude-profile')))
        self.assertEqual(self.client.call('atlas.erase', {'check': True})['pending'], [])
        self.assertTrue(owned.exists())
        result = self.client.call('atlas.erase', {})
        self.assertTrue(result['erased'])
        self.assertFalse(result['agent_history_kept'])
        self.assertFalse(owned.exists())
        self.assertTrue(other.exists())

    def test_a_workspace_folder_deleted_by_hand_still_blocks_erase(self):
        gone=self.ended();shutil.rmtree(gone['workspace'])
        self.assertIn('Clean up',self.client.call('session.delete',{'id':gone['id']},error=True))
        pending=self.client.call('atlas.erase',{'check':True})['pending']
        self.assertEqual([(p['id'],p['folder_missing']) for p in pending],[(gone['id'],True)])
        before=self.bookkeeping();self.assertFalse(self.client.call('atlas.erase',{})['erased']);self.assertEqual(self.bookkeeping(),before)

    def test_an_interrupted_cleanup_keeps_atlas_in_git_until_it_finishes_even_without_its_lock(self):
        first=self.ended();second=self.ended()
        _,r1=self.request_for(first);_,r2=self.request_for(second)
        self.client.call('project.remove',{'id':self.project})
        os.chmod(self.iso,0o500)
        try:self.assertTrue(self.call_commit(r1,error=True))
        finally:os.chmod(self.iso,0o700)
        self.assertEqual(self.client.call('session.workspace.cleanup.status',{'id':first['id']})['kind'],'finishing')
        # A sibling's last cleanup keeps Atlas's folder and lock while one is unfinished.
        self.assertEqual(self.call_commit(r2)['kind'],'removed')
        self.assertEqual(sorted(self.bookkeeping()),['atlas-iso','atlas-operation.lock'])
        # Even if the lock disappears, the retry recreates it and finishes.
        (self.repo/'.git/atlas-operation.lock').unlink()
        answer=self.call_commit(r1);self.assertEqual(answer['kind'],'removed')
        self.assertEqual(self.bookkeeping(),[]);self.assertEqual(self.git('branch','--list','atlas/*'),'')

    def bookkeeping(self):
        return [p.name for p in (self.repo/'.git').iterdir() if p.name.startswith('atlas-')]

    def test_removing_a_project_with_every_workspace_cleaned_takes_atlas_out_of_its_git(self):
        s=self.ended();_,r=self.request_for(s);self.assertEqual(self.call_commit(r)['kind'],'removed')
        self.assertEqual(self.bookkeeping(),[])
        self.client.call('project.remove',{'id':self.project})
        self.assertEqual(self.bookkeeping(),[])
        self.assertEqual(self.git('worktree','list','--porcelain').count('worktree '),1)
        self.assertEqual(self.git('branch','--list','atlas/*'),'')
        self.assertEqual((self.repo/'README.md').read_text(),'fixture\n')
        # Re-adding the project starts tasks as before; Atlas recreates its folder.
        self.project=self.client.call('project.add',{'path':str(self.repo)})['id']
        again=self.ended();self.assertTrue(Path(again['workspace'],'README.md').exists())
        self.assertEqual(sorted(self.bookkeeping()),['atlas-iso','atlas-operation.lock'])

    def test_a_removed_projects_last_cleanup_takes_atlas_out_and_a_kept_workspace_keeps_it(self):
        first=self.ended();second=self.ended();kept=self.ended();(Path(kept['workspace'])/'notes.md').write_text('unsaved')
        _,r1=self.request_for(first);_,r2=self.request_for(second)
        self.client.call('project.remove',{'id':self.project})
        self.assertEqual(sorted(self.bookkeeping()),['atlas-iso','atlas-operation.lock'])
        self.assertEqual(self.call_commit(r1)['kind'],'removed');self.assertEqual(self.call_commit(r2)['kind'],'removed')
        self.assertEqual(sorted(self.bookkeeping()),['atlas-iso','atlas-operation.lock'])
        self.assertTrue((Path(kept['workspace'])/'notes.md').exists())
        (Path(kept['workspace'])/'notes.md').unlink();_,r3=self.request_for(kept)
        self.assertEqual(self.call_commit(r3)['kind'],'removed');self.assertEqual(self.bookkeeping(),[])
        self.assertEqual(self.git('branch','--list','atlas/*'),'');self.git('fsck','--no-progress')

if __name__=='__main__':
    suite=unittest.defaultTestLoader.loadTestsFromTestCase(FullCleanupTests)
    result=unittest.TextTestRunner(verbosity=2).run(suite)
    raise SystemExit(not result.wasSuccessful())
