#!/usr/bin/env python3
"""Advisory cleanup against original disposable Git paths; never removes work."""
from contextlib import closing
import base64, hashlib, json, os, shlex, shutil, signal, sqlite3, subprocess, threading, time, unittest
from pathlib import Path
import test_runtime as runtime
import test_workspace_inspection as inspection
import test_workspace_ownership as ownership
import test_inspection_shutdown as shutdown
from unittest.mock import patch

# The look at each project's branch 10 s after the runtime starts (OG1) runs Git
# too: kept out, or a slow machine counts it beside the blocked previews.
os.environ.setdefault('ATLAS_TEST_LANDED_START_MS', '600000')

# The Git the runtime runs (a debug runtime's ATLAS_TEST_GIT: an older Git built
# for PL25's native runs), whose processes the causal fixtures watch for.
RUNTIME_GIT = os.environ.get('ATLAS_TEST_GIT', '/usr/bin/git')

class CleanupPreviewTests(unittest.TestCase):
    def setUp(self):
        runtime.private_profiles(self)
        fixtures=Path(os.environ.get('ATLAS_TEST_TMPDIR',runtime.ROOT/'build/test-fixtures')).resolve()
        fixtures.mkdir(parents=True,exist_ok=True)
        # Explicit creation prevents tempfile silently falling back when TMPDIR
        # is absent. The patch ends before the test and never changes os.environ.
        with patch.object(runtime.tempfile,'tempdir',str(fixtures)):
            runtime.RuntimeTests.setUp(self)
        self.assertTrue(self.root.is_relative_to(fixtures))
    tearDown=runtime.RuntimeTests.tearDown
    git=runtime.RuntimeTests.git
    launch=runtime.RuntimeTests.launch
    state=runtime.RuntimeTests.state
    wait_state=runtime.RuntimeTests.wait_state
    output=runtime.RuntimeTests.output
    ended=inspection.WorkspaceInspectionTests.ended
    metadata=ownership.OwnershipTests.metadata
    iso=ownership.OwnershipTests.iso
    write_state=ownership.OwnershipTests.write_state
    request=shutdown.InspectionShutdownTests.request
    signature=shutdown.InspectionShutdownTests.signature
    assert_gone=shutdown.InspectionShutdownTests.assert_gone

    def protected(self):
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db:
            records={t:db.execute('SELECT * FROM '+t+' ORDER BY 1').fetchall() for t in ['sessions','metadata','events','drafts','projects','integrations','output']}
        # A landing the runtime noticed by itself (OG1), at its own time: no preview writes one.
        records['integrations']=[r for r in records['integrations'] if not str(r[0]).startswith('outside:')]
        files={}
        for root in [self.repo,self.directory/'workspaces']:
            for p in root.rglob('*'):
                if p.is_file():
                    s=p.lstat();files[str(p)]=(s.st_dev,s.st_ino,s.st_mode,hashlib.sha256(p.read_bytes()).hexdigest())
        return records,files,self.git('rev-parse','HEAD'),self.git('show-ref'),self.git('worktree','list','--porcelain')

    def preview(self,s,target='refs/heads/main'):
        # A preview has the runtime's 30 s read deadline; padded fixtures take 6-13 s.
        before=self.protected();answer=self.client.call('session.workspace.cleanup.preview',{'id':s['id'],'target_ref':target},timeout=33);self.assertEqual(self.protected(),before)
        self.assertFalse(answer['mutation_performed']);self.assertFalse(answer['cleanup_authorized']);self.assertEqual(answer['session_id'],s['id']);self.assertEqual(answer['target_ref'],target)
        self.assertEqual(answer['eligible'],answer['kind']=='ready')
        return answer

    def wgit(self,s,*args):
        return subprocess.check_output(['/usr/bin/git','-C',s['workspace'],*args],stderr=subprocess.STDOUT,text=True).strip()

    def test_positive_clean_owned_tracked_checkout_is_advisory_and_archived_history_retained(self):
        s=self.ended('printf CLEANUP_HISTORY_RETAINED');a=self.preview(s)
        self.assertEqual(a['kind'],'ready');self.assertEqual(a['reason'],'clean_integrated_owned')
        self.assertEqual(a['workspace_head'],s['base_commit']);self.assertEqual(a['target_commit'],s['base_commit'])
        self.assertEqual(Path(s['workspace'],'README.md').read_text(),'fixture\n')
        self.assertIn('workspace_cleanup_preview_v1',self.client.call('hello')['capabilities'])
        self.assertIn('workspace_cleanup_v1',self.client.call('hello')['capabilities'])
        self.assertIn('unknown',self.client.call('session.workspace.cleanup',{'id':s['id']},error=True).lower())
        self.client.call('session.archive',{'id':s['id'],'archived':True});self.assertEqual(self.preview(self.state(s['id']))['kind'],'ready')

    def test_dirty_staged_and_untracked_files_refuse_but_ignored_and_finder_files_are_listed(self):
        s=self.ended();p=Path(s['workspace']);readme=p/'README.md';original=readme.read_bytes()
        readme.write_text('dirty');self.assertEqual(self.preview(s)['reason'],'workspace_dirty')
        self.wgit(s,'add','README.md');self.assertEqual(self.preview(s)['reason'],'workspace_dirty')
        self.wgit(s,'reset','-q','HEAD','README.md');readme.write_bytes(original)
        extra=p/'untracked';extra.write_text('keep');self.assertEqual(self.preview(s)['reason'],'workspace_dirty');extra.unlink()
        # CL1: ignored entries, Finder's .DS_Store (ignored or not) and Claude
        # Code's settings are listed with their size, and never removed by a preview.
        (self.repo/'.git/info/exclude').write_text('ignored\nbuild/\n')
        (p/'ignored').write_text('keep');(p/'.DS_Store').write_text('finder')
        (p/'build/deep').mkdir(parents=True);(p/'build/deep/out.o').write_bytes(b'x'*9000)
        (p/'.claude').mkdir();(p/'.claude/settings.local.json').write_text('{}')
        a=self.preview(s);self.assertEqual(a['kind'],'ready',a)
        listed={e['path']:e for e in a['disposable']}
        # A global gitignore may already ignore the settings file, so Git lists its folder.
        claude={'.claude','.claude/settings.local.json'}&set(listed);self.assertEqual(len(claude),1,listed)
        self.assertEqual(set(listed)-claude,{'ignored','.DS_Store','build'})
        self.assertEqual(listed['build']['kind'],'ignored');self.assertEqual(listed['.DS_Store']['kind'],'litter')
        self.assertGreaterEqual(listed['build']['bytes'],9000);self.assertEqual(listed['build']['entries'],2)
        self.assertGreaterEqual(a['disposable_bytes'],9000);self.assertGreater(a['workspace_bytes'],a['disposable_bytes'])
        self.assertEqual((p/'ignored').read_text(),'keep');self.assertTrue((p/'build/deep/out.o').exists())
        # Other files in the agent's settings folder are work, and refuse.
        (p/'.claude/notes.md').write_text('keep');self.assertEqual(self.preview(s)['reason'],'workspace_dirty')

    def test_empty_folders_and_ignored_repositories_go_and_others_refuse(self):
        s=self.ended();p=Path(s['workspace']);empty=p/'empty/inner';empty.mkdir(parents=True);self.assertEqual(self.preview(s)['kind'],'ready')
        nested=p/'nested';nested.mkdir();subprocess.run(['/usr/bin/git','init','-q',str(nested)],check=True)
        self.assertNotEqual(self.preview(s)['kind'],'ready');self.assertTrue((nested/'.git').is_dir())
        # WL2: in an ignored folder, repositories of their own are ignored content
        # (a clone, a package manager's checkout, a test's fixture).
        shutil.rmtree(nested);(self.repo/'.git/info/exclude').write_text('vendor/\n.build/\nbuild/\n')
        for path in ['vendor/lib','.build/checkouts/pkg','build/fixtures/repo']:
            clone=p/path;clone.mkdir(parents=True);subprocess.run(['/usr/bin/git','init','-q',str(clone)],check=True)
        a=self.preview(s);self.assertEqual(a['kind'],'ready',a);self.assertLessEqual({'vendor','.build','build'},{e['path'] for e in a['disposable']})
        # A worktree of a repository outside the workspace is that repository's.
        outside=self.root/'outside-repo';subprocess.run(['/usr/bin/git','init','-q',str(outside)],check=True)
        subprocess.run(['/usr/bin/git','-C',str(outside),'-c','user.name=t','-c','user.email=t@example.invalid','commit','-q','--allow-empty','-m','x'],check=True)
        tree=p/'build/tree';subprocess.run(['/usr/bin/git','-C',str(outside),'worktree','add','-q',str(tree)],check=True)
        # NL4: judged with the workspace: nothing in it is only there, then one file is.
        self.assertEqual(self.preview(s)['kind'],'ready');(tree/'new').write_text('only here')
        a=self.preview(s);self.assertEqual(a['reason'],'workspace_dirty',a);self.assertIn('1 uncommitted file',a['message']);self.assertTrue((tree/'.git').is_file())

    def test_tracked_links_are_checked_as_links(self):
        # WL2: a repository that tracks one symbolic link kept every workspace.
        outside=self.root/'outside.txt';outside.write_text('keep')
        os.symlink('README.md',self.repo/'link');os.symlink(outside,self.repo/'far');os.symlink('nowhere',self.repo/'dangling')
        self.git('add','link','far','dangling');self.git('commit','-qm','links')
        s=self.ended();p=Path(s['workspace']);a=self.preview(s);self.assertEqual(a['kind'],'ready',a)
        # Pointed elsewhere, replaced by a file, or a file replaced by a link: work.
        (p/'link').unlink();os.symlink('other',p/'link');self.assertEqual(self.preview(s)['reason'],'workspace_dirty')
        (p/'link').unlink();(p/'link').write_text('README.md');self.assertEqual(self.preview(s)['reason'],'workspace_dirty')
        (p/'link').unlink();os.symlink('README.md',p/'link');self.assertEqual(self.preview(s)['kind'],'ready')
        text=(p/'README.md').read_text();(p/'README.md').unlink();os.symlink(outside,p/'README.md');self.assertEqual(self.preview(s)['reason'],'workspace_dirty')
        (p/'README.md').unlink();(p/'README.md').write_text(text)
        # A link nobody committed is uncommitted work.
        os.symlink('README.md',p/'new-link');self.assertEqual(self.preview(s)['reason'],'workspace_dirty')
        self.assertEqual(outside.read_text(),'keep')

    def test_new_commits_require_exact_integration_and_original_baseline_stays_unchanged(self):
        s=self.ended();p=Path(s['workspace']);(p/'README.md').write_text('committed result\n');self.wgit(s,'add','README.md');self.wgit(s,'commit','-qm','workspace work')
        self.assertEqual(self.preview(s)['reason'],'unmerged_commits');head=self.wgit(s,'rev-parse','HEAD')
        self.git('merge','--ff-only',s['branch']);a=self.preview(s);self.assertEqual(a['kind'],'ready');self.assertEqual(a['workspace_head'],head);self.assertEqual(a['base_commit'],s['base_commit']);self.assertEqual(self.state(s['id']),s)

    def test_exact_local_ref_validation_missing_and_remote_fallback_refused(self):
        s=self.ended();self.git('update-ref','refs/remotes/refs/heads/missing',s['base_commit'])
        for target in ['refs/heads/missing','refs/remotes/origin/main','refs/tags/main','main','refs/heads/*','refs/heads/main..x','refs/heads/main/']:
            self.assertNotEqual(self.preview(s,target)['kind'],'ready',target)
        self.assertEqual(self.preview(s)['kind'],'ready')

    def test_symbolic_local_targets_and_workspace_branches_never_grant_authority(self):
        s=self.ended();base=s['base_commit']
        for destination in ['refs/heads/nested/destination','refs/remotes/origin/only-remote']:
            self.git('update-ref',destination,base);self.git('symbolic-ref','refs/heads/main',destination)
            answer=self.preview(s)
            self.assertEqual(answer['kind'],'refused');self.assertEqual(answer['reason'],'target_invalid')
            self.assertEqual(self.state(s['id']),s)
            self.git('update-ref','--no-deref','refs/heads/main',base)
            self.assertEqual(self.preview(s)['kind'],'ready')
        self.git('pack-refs','--all');self.assertEqual(self.preview(s)['kind'],'ready')

    def test_git_lock_requires_original_atlas_retention_reason(self):
        s=self.ended();self.git('worktree','unlock',s['workspace'])
        self.git('worktree','lock','--reason','Unrelated manual lock: preserve this checkout',s['workspace'])
        answer=self.preview(s)
        self.assertEqual(answer['kind'],'refused');self.assertEqual(answer['reason'],'worktree_locked')
        self.assertEqual(self.state(s['id']),s)
        self.git('worktree','unlock',s['workspace'])
        self.git('worktree','lock','--reason','Atlas workspace: retain until explicitly reviewed',s['workspace'])
        self.assertEqual(self.preview(s)['kind'],'ready')

    def test_replacement_refs_and_legacy_grafts_never_hide_unmerged_original_commits(self):
        s=self.ended();self.wgit(s,'commit','--allow-empty','-qm','Unmerged workspace commit')
        head=self.wgit(s,'rev-parse','HEAD');self.git('commit','--allow-empty','-qm','Unrelated target commit');target=self.git('rev-parse','HEAD')
        self.assertEqual(self.preview(s)['reason'],'unmerged_commits')
        self.git('replace','--graft',target,head)
        self.assertEqual(self.preview(s)['reason'],'unmerged_commits');self.assertEqual(self.state(s['id']),s)
        self.git('replace','-d',target)
        graft=self.repo/'.git/info/grafts';graft.write_text(target+' '+head+'\n')
        self.assertEqual(self.preview(s)['reason'],'unmerged_commits');self.assertEqual(graft.read_text(),target+' '+head+'\n');self.assertEqual(self.state(s['id']),s)
        graft.unlink()
        # Explicit fixture integration supplies actual original commit ancestry.
        self.git('merge','--no-edit',s['branch']);answer=self.preview(s)
        self.assertEqual(answer['kind'],'ready');self.assertEqual(answer['workspace_head'],head);self.assertEqual(answer['base_commit'],s['base_commit'])

    def test_replaced_registered_root_and_common_directory_refused(self):
        s=self.ended();held=self.repo.with_name('original-held');self.repo.rename(held);self.repo.mkdir();subprocess.run(['/usr/bin/git','init','-q',str(self.repo)],check=True)
        before=list(self.repo.rglob('*'));answer=self.client.call('session.workspace.cleanup.preview',{'id':s['id'],'target_ref':'refs/heads/main'});self.assertEqual(answer['kind'],'unavailable');self.assertEqual(list(self.repo.rglob('*')),before)
        self.assertFalse((self.repo/'.git/atlas-operation.lock').exists());self.assertTrue(Path(s['workspace']).is_dir())

    def test_filter_marker_git_operation_and_index_flags_refused_without_execution(self):
        s=self.ended();p=Path(s['workspace']);marker=self.root/'filter-executed'
        self.git('config','filter.demo.clean','touch '+str(marker));(p/'.gitattributes').write_text('README.md filter=demo\n')
        self.assertEqual(self.preview(s)['reason'],'workspace_dirty');self.assertFalse(marker.exists());(p/'.gitattributes').unlink();self.git('config','--remove-section','filter.demo')
        gitdir=Path(self.wgit(s,'rev-parse','--absolute-git-dir'));(gitdir/'MERGE_HEAD').write_text(s['base_commit']+'\n');a=self.preview(s);self.assertEqual(a['reason'],'unreadable');self.assertIn('Git operation',a['message']);(gitdir/'MERGE_HEAD').unlink()
        for flag,undo in [('--assume-unchanged','--no-assume-unchanged'),('--skip-worktree','--no-skip-worktree')]:
            self.wgit(s,'update-index',flag,'README.md');a=self.preview(s);self.assertEqual(a['reason'],'unreadable');self.assertIn('ignore changes to README.md',a['message']);self.wgit(s,'update-index',undo,'README.md')
        self.assertEqual(self.preview(s)['kind'],'ready');self.assertFalse(marker.exists())

    def test_git_lfs_files_holding_their_stored_content_are_ready_without_running_git_lfs(self):
        # LF2: a pointer checked out as is, or replaced by exactly the content it
        # names while that content is in the repository's Git LFS storage.
        content=b'model weights\n'*4096;oid=hashlib.sha256(content).hexdigest()
        pointer=('version https://git-lfs.github.com/spec/v1\noid sha256:%s\nsize %d\n'%(oid,len(content))).encode()
        # Where Git LFS is installed, its own filter would try to download the object.
        for key,value in [('clean','cat'),('smudge','cat'),('process',''),('required','false')]:
            self.git('config','filter.lfs.'+key,value)
        (self.repo/'.gitattributes').write_text('*.bin filter=lfs diff=lfs merge=lfs -text\n');(self.repo/'model.bin').write_bytes(pointer)
        (self.repo/'plain.bin').write_bytes(b'not a pointer\n');self.git('add','.gitattributes','model.bin','plain.bin');self.git('commit','-qm','lfs')
        s=self.ended();p=Path(s['workspace']);marker=self.root/'lfs-ran'
        for key in ['clean','smudge','process']:
            self.git('config','filter.lfs.'+key,'/usr/bin/touch '+shlex.quote(str(marker)))
        self.assertEqual(p.joinpath('model.bin').read_bytes(),pointer)
        self.assertEqual(self.preview(s)['kind'],'ready')
        p.joinpath('model.bin').write_bytes(content)
        self.assertEqual(self.preview(s)['reason'],'workspace_dirty')
        stored=self.repo/'.git/lfs/objects'/oid[:2]/oid[2:4]/oid;stored.parent.mkdir(parents=True,exist_ok=True);stored.write_bytes(content)
        self.assertEqual(self.preview(s)['kind'],'ready')
        self.assertEqual(self.preview(s)['kind'],'ready')  # from the digest cache
        p.joinpath('model.bin').write_bytes(content[:-1]+b'!')
        self.assertEqual(self.preview(s)['reason'],'workspace_dirty')
        p.joinpath('model.bin').write_bytes(content+b'more')
        self.assertEqual(self.preview(s)['reason'],'workspace_dirty')
        p.joinpath('model.bin').write_bytes(content)
        for damaged in [content[:-1],content[:-1]+b'?']:
            stored.write_bytes(damaged);self.assertEqual(self.preview(s)['reason'],'workspace_dirty')
        stored.write_bytes(content);self.assertEqual(self.preview(s)['kind'],'ready')
        # A file under the lfs attribute whose blob isn't a pointer must match it.
        p.joinpath('plain.bin').write_bytes(b'not a pointer, changed\n')
        self.assertEqual(self.preview(s)['reason'],'workspace_dirty')
        p.joinpath('plain.bin').write_bytes(b'not a pointer\n');p.joinpath('model.bin').write_bytes(pointer)
        self.assertEqual(self.preview(s)['kind'],'ready')
        self.assertFalse(marker.exists())

    def test_active_session_refused_and_live_terminal_controls_preserved(self):
        s,_=self.launch('printf LIVE_READY; while IFS= read -r line; do printf "REPLY=%s\\n" "$line"; done');s=self.wait_state(s['id'],{'running'})
        self.assertIn('Stop',self.client.call('session.workspace.cleanup.preview',{'id':s['id'],'target_ref':'refs/heads/main'},error=True))
        self.client.call('session.input',{'id':s['id'],'data':base64.b64encode(b'after-refusal\n').decode()});deadline=time.monotonic()+20
        while b'REPLY=after-refusal' not in self.output(s['id']) and time.monotonic()<deadline:time.sleep(.02)
        self.assertIn(b'REPLY=after-refusal',self.output(s['id']));self.client.call('session.stop',{'id':s['id']});self.wait_state(s['id'],{'stopped'})

    def test_false_clean_bytes_executable_modes_and_a_submodule_are_retained(self):
        s=self.ended();p=Path(s['workspace']);readme=p/'README.md';stat=readme.stat()
        self.git('config','core.trustctime','false');self.git('config','core.checkStat','minimal')
        self.wgit(s,'status','--porcelain');readme.write_bytes(b'damage!\n');os.utime(readme,ns=(stat.st_atime_ns,stat.st_mtime_ns))
        self.assertNotEqual(self.preview(s)['kind'],'ready');readme.write_text('fixture\n')
        readme.chmod(0o755);self.assertEqual(self.preview(s)['reason'],'workspace_dirty');readme.chmod(0o644)
        self.wgit(s,'checkout','--detach','-q',s['base_commit']);self.assertEqual(self.preview(s)['kind'],'ready')  # merged all the same
        self.wgit(s,'checkout','-q',s['branch']);self.wgit(s,'update-index','--add','--cacheinfo','160000,'+s['base_commit']+',module')
        self.assertNotEqual(self.preview(s)['kind'],'ready');self.assertTrue(readme.is_file())

    def block_previews(self, sessions):
        config=self.repo/'.git/config';held=config.with_name('config-preview-fixture-held');config.rename(held);os.mkfifo(config)
        try:
            self.blocked_since=time.monotonic()  # each blocked Git's own 5 s limit starts after this
            for index,s in enumerate(sessions):self.request(self.client.process,'blocked-preview-'+str(index),'session.workspace.cleanup.preview',{'id':s['id'],'target_ref':'refs/heads/main'})
            deadline=time.monotonic()+20;children=[]
            while time.monotonic()<deadline:
                rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                children=[int(r.split()[0]) for r in rows if len(r.split(None,2))==3 and r.split(None,2)[1]==str(self.client.process.pid) and RUNTIME_GIT in r.split(None,2)[2] and str(self.repo) in r]
                if len(children)==len(sessions):break
                time.sleep(.02)
            self.assertEqual(len(children),len(sessions));owned={pid:self.signature(pid) for pid in children}
            for pid,sig in owned.items():
                self.assertIsNotNone(sig);self.assertEqual(int(subprocess.check_output(['ps','-p',str(pid),'-o','pgid='],text=True)),pid)
            return config,held,owned
        except BaseException:
            fd=os.open(config,os.O_RDWR|os.O_NONBLOCK);config.unlink();held.rename(config);os.close(fd)
            raise

    def unblock(self, blocked):
        config,held,owned=blocked
        fd=os.open(config,os.O_RDWR|os.O_NONBLOCK);config.unlink();held.rename(config);os.close(fd)
        deadline=time.monotonic()+3
        while any(self.signature(pid)==sig for pid,sig in owned.items()) and time.monotonic()<deadline:time.sleep(.02)
        for pid,sig in owned.items():
            if self.signature(pid)==sig:
                self.assertEqual(int(subprocess.check_output(['ps','-p',str(pid),'-o','pgid='],text=True)),pid);os.killpg(pid,signal.SIGKILL)

    def raw_reply(self, identity, replies, timeout=12):
        deadline=time.monotonic()+timeout
        while identity not in replies:
            response=self.client.messages.get(timeout=max(.01,deadline-time.monotonic()))
            self.assertIsNotNone(response);self.assertNotIn(response['id'],replies);replies[response['id']]=response
        return replies.pop(identity)

    def test_two_actual_blocked_previews_timeout_without_delaying_input_or_stop(self):
        a=self.ended('printf PREVIEW_A');b=self.ended('printf PREVIEW_B')
        live,_=self.launch('printf "PREVIEW_PID=%s\\n" "$$"; while IFS= read -r line; do printf "PREVIEW_REPLY=%s\\n" "$line"; done');self.wait_state(live['id'],{'running'})
        deadline=time.monotonic()+20
        while b'PREVIEW_PID=' not in self.output(live['id']) and time.monotonic()<deadline:time.sleep(.02)
        pid=int(self.output(live['id']).split(b'PREVIEW_PID=')[1].split()[0]);signature=self.signature(pid)
        blocked=self.block_previews([a,b]);replies={}
        try:
            start=time.monotonic();self.request(self.client.process,'third-preview','session.workspace.cleanup.preview',{'id':a['id'],'target_ref':'refs/heads/main'})
            self.assertIn('Two repository inspections',self.raw_reply('third-preview',replies)['error']['message']);self.assertLess(time.monotonic()-start,2)
            self.request(self.client.process,'input-preview','session.input',{'id':live['id'],'data':base64.b64encode(b'during-preview\n').decode()})
            self.assertNotIn('error',self.raw_reply('input-preview',replies));self.assertEqual(self.signature(pid),signature)
            self.request(self.client.process,'output-preview','session.output',{'id':live['id'],'after':0})
            # Output is durable asynchronously; poll using independently identified
            # requests while held preview replies are collected by their real IDs.
            for index in range(60):
                answer=self.raw_reply('output-preview',replies)['result']
                rendered=b''.join(base64.b64decode(x['data']) for x in answer['chunks'])
                if b'PREVIEW_REPLY=during-preview' in rendered:break
                time.sleep(.02);self.request(self.client.process,'output-preview','session.output',{'id':live['id'],'after':0})
            self.assertEqual(rendered.count(b'PREVIEW_REPLY=during-preview'),1);self.assertEqual(self.signature(pid),signature)
            start=time.monotonic();self.request(self.client.process,'stop-preview','session.stop',{'id':live['id']});self.assertNotIn('error',self.raw_reply('stop-preview',replies));self.assertLess(time.monotonic()-start,2)
            for index in range(2):
                result=self.raw_reply('blocked-preview-'+str(index),replies)['result'];self.assertEqual(result['kind'],'unavailable');self.assertFalse(result['cleanup_authorized']);self.assertIn('timed out',result['message'])
            self.assert_gone(blocked[2]);self.assertFalse(replies)
        finally:self.unblock(blocked)
        self.wait_state(live['id'],{'stopped'});self.assertEqual(self.state(a['id']),a);self.assertEqual(self.state(b['id']),b)
        for s in [a,b]:self.assertEqual(self.preview(s)['kind'],'ready')

    def test_shutdown_cancels_two_owned_preview_git_groups_and_retains_histories(self):
        a=self.ended('printf SHUTDOWN_PREVIEW_A');b=self.ended('printf SHUTDOWN_PREVIEW_B');before=self.protected()
        for attempt in range(5):
            blocked=self.block_previews([a,b])
            if time.monotonic()-self.blocked_since<3:break
            # A slow Mac: too little is left of the Gits' own 5 s to tell a cancellation from it.
            self.unblock(blocked);replies={}
            for index in range(2):self.raw_reply('blocked-preview-'+str(index),replies)
        else:self.fail('two previews were never blocked within 3 s')
        try:
            self.request(self.client.process,'shutdown-preview','shutdown');self.assertEqual(self.client.process.wait(timeout=15),0)
            self.assertLess(time.monotonic()-self.blocked_since,5,'cancelled, not left to their own limit');self.assert_gone(blocked[2])
        finally:self.unblock(blocked)
        self.assertEqual(self.protected(),before);self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        for s in [a,b]:self.assertEqual(self.state(s['id']),s);self.assertEqual(self.preview(s)['kind'],'ready')

    def test_a_half_deleted_workspace_says_so(self):
        s=self.ended()
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db,db:
            db.execute('INSERT INTO metadata(key,value) VALUES(?,?)',('workspace_interrupted:'+s['id'],'{"version":1,"target":null}'))
        self.assertEqual(self.preview(s)['reason'],'cleanup_intent_present')
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db,db:
            db.execute('DELETE FROM metadata WHERE key=?',('workspace_interrupted:'+s['id'],))
        self.assertEqual(self.preview(s)['kind'],'ready')

if __name__=='__main__':unittest.main()
