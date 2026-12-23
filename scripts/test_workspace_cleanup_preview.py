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

def _older_git():
    words = subprocess.check_output([RUNTIME_GIT, '--version'], text=True).split()
    return tuple(int(part) for part in words[2].split('.')[:2]) < (2, 42)

# PL25: the proof's last Git read of its configuration sources: `git var
# GIT_ATTR_GLOBAL`, or with the fallback for Git before 2.42 (that Git, or the
# fallback forced in debug builds by ATLAS_TEST_GIT_VAR_UNSUPPORTED), the
# `core.attributesFile` read.
LAST_SOURCE_READ = 'core.attributesFile' if os.environ.get('ATLAS_TEST_GIT_VAR_UNSUPPORTED') or _older_git() else 'var GIT_ATTR_GLOBAL'

class CleanupPreviewTests(unittest.TestCase):
    def setUp(self):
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

    def test_corrupt_sqlite_query_is_bounded_nonfatal_and_retains_original_history(self):
        # Corrupt-schema negative control, not evidence of an ordinary-schema
        # performance failure. The read must still release its real wire slot.
        s=self.ended('printf BOUNDED_SQL_HISTORY');before=self.protected()
        dbpath=self.directory/'atlas.sqlite3'
        paths=[self.directory,dbpath,self.directory/'atlas.sqlite3-wal',self.directory/'atlas.sqlite3-shm']
        family={p.name:(p.stat().st_dev,p.stat().st_ino) for p in paths}
        self.assertEqual(self.preview(s)['kind'],'ready')
        with closing(sqlite3.connect(dbpath)) as db,db:
            self.assertEqual(db.execute('SELECT count(*) FROM integrations').fetchone()[0],0)
            schema=db.execute("SELECT sql FROM sqlite_master WHERE tbl_name='integrations' AND sql IS NOT NULL ORDER BY type DESC").fetchall()
            self.assertTrue(schema[0][0].startswith('CREATE TABLE '))
            db.execute('DROP TABLE integrations')
            db.execute("CREATE VIEW integrations AS WITH RECURSIVE many(x) AS (VALUES(0) UNION ALL SELECT x+1 FROM many WHERE x<1000000000) SELECT CAST(x AS TEXT) AS state FROM many")
        process=self.client.process;identity=self.signature(process.pid)
        self.assertIsNotNone(identity);self.assertIn(str(self.directory),identity)
        replies={}
        try:
            started=time.monotonic()
            self.request(process,'bounded-sql-preview','session.workspace.cleanup.preview',{'id':s['id'],'target_ref':'refs/heads/main'})
            self.request(process,'bounded-sql-live-control','hello')
            self.assertNotIn('error',self.raw_reply('bounded-sql-live-control',replies,timeout=3))
            answer=self.raw_reply('bounded-sql-preview',replies,timeout=33)['result']
            self.assertLess(time.monotonic()-started,33)
            self.assertEqual(answer['kind'],'unavailable');self.assertFalse(answer['eligible'])
            self.assertFalse(answer['mutation_performed']);self.assertFalse(answer['cleanup_authorized'])
            self.assertEqual(answer['session_id'],s['id']);self.assertEqual(answer['base_commit'],s['base_commit'])
            self.assertIn('interrupt',answer['message'].lower());self.assertFalse(replies)
            self.assertEqual(self.signature(process.pid),identity)
            with closing(sqlite3.connect(dbpath)) as db:
                self.assertEqual(db.execute("SELECT type FROM sqlite_master WHERE name='integrations'").fetchone()[0],'view')
        finally:
            # Restore the exact originally empty table/index SQL even when the
            # original unfixed worker outlives this observer. No user signals.
            with closing(sqlite3.connect(dbpath)) as db,db:
                db.execute('DROP VIEW integrations')
                for (sql,) in schema:db.execute(sql)
        self.assertEqual(self.state(s['id']),s);self.assertEqual(self.protected(),before)
        self.assertEqual({p.name:(p.stat().st_dev,p.stat().st_ino) for p in paths},family)
        self.assertEqual(self.preview(s)['kind'],'ready')
        self.assertEqual(self.signature(process.pid),identity)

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

    def test_empty_folders_are_listed_but_nested_repositories_refuse(self):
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
        a=self.preview(s);self.assertEqual(a['reason'],'disposable_uncertain',a);self.assertIn('build/tree',a['message']);self.assertTrue((tree/'.git').is_file())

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
        self.git('symbolic-ref','refs/heads/'+s['branch'],'refs/heads/nested/destination')
        self.assertNotEqual(self.preview(s)['kind'],'ready');self.assertEqual(self.state(s['id']),s)
        self.git('update-ref','--no-deref','refs/heads/'+s['branch'],base)
        self.assertEqual(self.preview(s)['kind'],'ready')
        self.git('pack-refs','--all');self.assertEqual(self.preview(s)['kind'],'ready')

    def test_git_lock_requires_original_atlas_retention_reason(self):
        s=self.ended();self.git('worktree','unlock',s['workspace'])
        self.git('worktree','lock','--reason','Unrelated manual lock: preserve this checkout',s['workspace'])
        answer=self.preview(s)
        self.assertEqual(answer['kind'],'refused');self.assertEqual(answer['reason'],'retention_lock_uncertain')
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

    def test_tracked_executable_owner_permission_loss_is_refused_even_with_other_execute_bits(self):
        executable=self.repo/'executable.sh';executable.write_text('#!/bin/sh\nprintf retained\n');executable.chmod(0o755)
        self.git('add','executable.sh');self.git('commit','-qm','Tracked executable fixture')
        s=self.ended();p=Path(s['workspace'])/'executable.sh'
        self.assertEqual(self.preview(s)['kind'],'ready')
        for mode in [0o645,0o654]:
            for filemode in ['true','false']:
                self.wgit(s,'config','core.filemode',filemode);p.chmod(mode)
                status=self.wgit(s,'status','--porcelain')
                self.assertEqual(bool(status),filemode=='true')
                answer=self.preview(s)
                self.assertEqual(answer['kind'],'refused');self.assertEqual(answer['reason'],'content_uncertain')
                self.assertEqual(self.state(s['id']),s);self.assertEqual(p.stat().st_mode & 0o777,mode)
                p.chmod(0o755);self.assertEqual(self.preview(s)['kind'],'ready')

    def test_missing_owner_binding_and_future_owner_are_not_adopted(self):
        s=self.ended();v=self.metadata();saved=json.loads(json.dumps(v));v['active_worktrees'][s['branch']].pop('atlas_owner');self.write_state(v);self.assertNotEqual(self.preview(s)['kind'],'ready')
        self.write_state(saved);v=self.metadata();v['active_worktrees'][s['branch']]['atlas_owner']['version']=999;self.write_state(v);self.assertNotEqual(self.preview(s)['kind'],'ready')
        self.write_state(saved)
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db,db:db.execute('DELETE FROM metadata WHERE key=?',('worktree_identity:'+s['id'],))
        self.assertNotEqual(self.preview(s)['kind'],'ready');self.assertEqual(self.state(s['id']),s)

    def test_unlocked_symlink_and_replaced_original_workspace_refused(self):
        s=self.ended();p=Path(s['workspace']);self.git('worktree','unlock',str(p));self.assertNotEqual(self.preview(s)['kind'],'ready')
        self.git('worktree','lock','--reason','Atlas workspace: retain until explicitly reviewed',str(p));self.assertEqual(self.preview(s)['kind'],'ready')
        held=p.with_name(p.name+'-held');p.rename(held);self.assertNotEqual(self.preview(s)['kind'],'ready');p.symlink_to(held,target_is_directory=True);self.assertNotEqual(self.preview(s)['kind'],'ready');p.unlink();p.mkdir();(p/'unrelated').write_text('retain replacement');self.assertNotEqual(self.preview(s)['kind'],'ready');self.assertEqual((p/'unrelated').read_text(),'retain replacement')

    def test_replaced_registered_root_and_common_directory_refused(self):
        s=self.ended();held=self.repo.with_name('original-held');self.repo.rename(held);self.repo.mkdir();subprocess.run(['/usr/bin/git','init','-q',str(self.repo)],check=True)
        before=list(self.repo.rglob('*'));answer=self.client.call('session.workspace.cleanup.preview',{'id':s['id'],'target_ref':'refs/heads/main'});self.assertEqual(answer['kind'],'unavailable');self.assertEqual(list(self.repo.rglob('*')),before)
        self.assertFalse((self.repo/'.git/atlas-operation.lock').exists());self.assertTrue(Path(s['workspace']).is_dir())

    def test_filter_marker_git_operation_and_index_flags_refused_without_execution(self):
        s=self.ended();p=Path(s['workspace']);marker=self.root/'filter-executed'
        self.git('config','filter.demo.clean','touch '+str(marker));(p/'.gitattributes').write_text('README.md filter=demo\n')
        self.assertEqual(self.preview(s)['reason'],'content_filter');self.assertFalse(marker.exists());(p/'.gitattributes').unlink();self.git('config','--remove-section','filter.demo')
        gitdir=Path(self.wgit(s,'rev-parse','--absolute-git-dir'));(gitdir/'MERGE_HEAD').write_text(s['base_commit']+'\n');self.assertEqual(self.preview(s)['reason'],'git_operation');(gitdir/'MERGE_HEAD').unlink()
        for flag,undo in [('--assume-unchanged','--no-assume-unchanged'),('--skip-worktree','--no-skip-worktree')]:
            self.wgit(s,'update-index',flag,'README.md');self.assertEqual(self.preview(s)['reason'],'index_uncertain');self.wgit(s,'update-index',undo,'README.md')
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
        self.assertEqual(self.preview(s)['reason'],'lfs_content_missing')
        stored=self.repo/'.git/lfs/objects'/oid[:2]/oid[2:4]/oid;stored.parent.mkdir(parents=True);stored.write_bytes(content)
        self.assertEqual(self.preview(s)['kind'],'ready')
        self.assertEqual(self.preview(s)['kind'],'ready')  # from the digest cache
        p.joinpath('model.bin').write_bytes(content[:-1]+b'!')
        self.assertEqual(self.preview(s)['reason'],'workspace_dirty')
        p.joinpath('model.bin').write_bytes(content+b'more')
        self.assertEqual(self.preview(s)['reason'],'workspace_dirty')
        p.joinpath('model.bin').write_bytes(content)
        for damaged in [content[:-1],content[:-1]+b'?']:
            stored.write_bytes(damaged);self.assertEqual(self.preview(s)['reason'],'lfs_content_missing')
        stored.write_bytes(content);self.assertEqual(self.preview(s)['kind'],'ready')
        # Any other filter still needs manual inspection.
        attributes=self.repo/'.git/info/attributes';attributes.write_text('README.md filter=demo\n')
        self.assertEqual(self.preview(s)['reason'],'content_filter');attributes.unlink()
        # A file under the lfs attribute whose blob isn't a pointer must match it.
        p.joinpath('plain.bin').write_bytes(b'not a pointer, changed\n')
        self.assertEqual(self.preview(s)['reason'],'workspace_dirty')
        p.joinpath('plain.bin').write_bytes(b'not a pointer\n');p.joinpath('model.bin').write_bytes(pointer)
        self.assertEqual(self.preview(s)['kind'],'ready')
        self.assertFalse(marker.exists())

    def test_active_session_refused_and_live_terminal_controls_preserved(self):
        s,_=self.launch('printf LIVE_READY; while IFS= read -r line; do printf "REPLY=%s\\n" "$line"; done');s=self.wait_state(s['id'],{'running'})
        self.assertIn('Stop',self.client.call('session.workspace.cleanup.preview',{'id':s['id'],'target_ref':'refs/heads/main'},error=True))
        self.client.call('session.input',{'id':s['id'],'data':base64.b64encode(b'after-refusal\n').decode()});deadline=time.monotonic()+2
        while b'REPLY=after-refusal' not in self.output(s['id']) and time.monotonic()<deadline:time.sleep(.02)
        self.assertIn(b'REPLY=after-refusal',self.output(s['id']));self.client.call('session.stop',{'id':s['id']});self.wait_state(s['id'],{'stopped'})

    def test_false_clean_bytes_executable_modes_detached_and_submodule_are_retained(self):
        s=self.ended();p=Path(s['workspace']);readme=p/'README.md';stat=readme.stat()
        self.git('config','core.trustctime','false');self.git('config','core.checkStat','minimal')
        self.wgit(s,'status','--porcelain');readme.write_bytes(b'damage!\n');os.utime(readme,ns=(stat.st_atime_ns,stat.st_mtime_ns))
        self.assertNotEqual(self.preview(s)['kind'],'ready');readme.write_text('fixture\n')
        self.git('config','core.filemode','false');readme.chmod(0o755)
        self.assertEqual(self.wgit(s,'status','--porcelain'),'');self.assertEqual(self.preview(s)['reason'],'content_uncertain');readme.chmod(0o644)
        self.wgit(s,'checkout','--detach','-q',s['base_commit']);self.assertNotEqual(self.preview(s)['kind'],'ready')
        self.wgit(s,'checkout','-q',s['branch']);self.wgit(s,'update-index','--add','--cacheinfo','160000,'+s['base_commit']+',module')
        self.assertNotEqual(self.preview(s)['kind'],'ready');self.assertTrue(readme.is_file())

    def test_original_baseline_rewrite_and_wrong_owner_refused_without_recapture(self):
        s=self.ended();v=self.metadata();saved=json.loads(json.dumps(v));v['active_worktrees'][s['branch']]['atlas_owner']['session_id']='00000000-0000-4000-8000-000000000000'
        self.write_state(v);self.assertNotEqual(self.preview(s)['kind'],'ready');self.write_state(saved)
        tree=self.git('rev-parse','HEAD^{tree}');unrelated=self.git('commit-tree',tree,'-m','unrelated baseline')
        self.wgit(s,'reset','--hard',unrelated);self.git('update-ref','refs/heads/main',unrelated)
        self.assertEqual(self.preview(s)['reason'],'baseline_conflict');self.assertEqual(self.state(s['id']),s)

    def block_previews(self, sessions):
        config=self.repo/'.git/config';held=config.with_name('config-preview-fixture-held');config.rename(held);os.mkfifo(config)
        try:
            for index,s in enumerate(sessions):self.request(self.client.process,'blocked-preview-'+str(index),'session.workspace.cleanup.preview',{'id':s['id'],'target_ref':'refs/heads/main'})
            deadline=time.monotonic()+3;children=[]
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
        deadline=time.monotonic()+3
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
        a=self.ended('printf SHUTDOWN_PREVIEW_A');b=self.ended('printf SHUTDOWN_PREVIEW_B');before=self.protected();blocked=self.block_previews([a,b])
        try:
            self.request(self.client.process,'shutdown-preview','shutdown');self.assertEqual(self.client.process.wait(timeout=5),0);self.assert_gone(blocked[2])
        finally:self.unblock(blocked)
        self.assertEqual(self.protected(),before);self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        for s in [a,b]:self.assertEqual(self.state(s['id']),s);self.assertEqual(self.preview(s)['kind'],'ready')

    def test_history_changed_after_capture_refuses_stale_preview_then_explicit_refresh(self):
        s=self.ended('printf CHANGING_PREVIEW_HISTORY');config=self.repo/'.git/config';identity=(config.stat().st_dev,config.stat().st_ino)
        blocked=self.block_previews([s]);replies={}
        try:
            self.request(self.client.process,'archive-during-preview','session.archive',{'id':s['id'],'archived':True})
            self.assertNotIn('error',self.raw_reply('archive-during-preview',replies))
        finally:self.unblock(blocked)
        result=self.raw_reply('blocked-preview-0',replies)['result']
        self.assertEqual(result['kind'],'unavailable');self.assertIn('changed',result['message']);self.assertFalse(result['cleanup_authorized']);self.assertFalse(replies)
        self.assertEqual((config.stat().st_dev,config.stat().st_ino),identity)
        current=self.state(s['id']);self.assertTrue(current['archived'])
        for key in ('id','workspace','branch','base_commit','created_at'):self.assertEqual(current[key],s[key])
        self.assertEqual(self.preview(current)['kind'],'ready')

    def test_prior_cleanup_intent_future_binding_and_corrupt_iso_never_grant_authority(self):
        s=self.ended()
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db,db:
            db.execute('INSERT INTO metadata(key,value) VALUES(?,?)',('workspace_interrupted:'+s['id'],'{"version":1,"target":null}'))
        self.assertEqual(self.preview(s)['reason'],'cleanup_intent_present')
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db,db:
            db.execute('DELETE FROM metadata WHERE key=?',('workspace_interrupted:'+s['id'],))
            key='worktree_identity:'+s['id'];raw=db.execute('SELECT value FROM metadata WHERE key=?',(key,)).fetchone()[0];value=json.loads(raw);value['version']=999
            db.execute('UPDATE metadata SET value=? WHERE key=?',(json.dumps(value),key))
        self.assertNotEqual(self.preview(s)['kind'],'ready')
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db,db:db.execute('UPDATE metadata SET value=? WHERE key=?',(raw,key))
        state=self.iso/'state.json';original=state.read_bytes();state.write_bytes(b'{corrupt retained state')
        self.assertNotEqual(self.preview(s)['kind'],'ready');self.assertEqual(state.read_bytes(),b'{corrupt retained state');state.write_bytes(original)
        self.assertEqual(self.preview(s)['kind'],'ready')

    def during_real_content_check(self, edit):
        large=self.repo/'large-tracked.bin'
        with large.open('wb') as stream:
            for _ in range(128):stream.write(b'original tracked proof\n'.ljust(1024*1024,b'x'))
        self.git('add','large-tracked.bin');self.git('commit','-qm','bounded content check fixture')
        s=self.ended();process=self.client.process;observed={};errors=[]
        def watch():
            try:
                deadline=time.monotonic()+10
                while time.monotonic()<deadline:
                    rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                    for row in rows:
                        fields=row.split(None,2)
                        if len(fields)==3 and fields[1]==str(process.pid) and RUNTIME_GIT in fields[2] and 'hash-object --no-filters' in fields[2] and s['workspace'] in fields[2]:
                            edit(s);observed.update(pid=int(fields[0]),argv=fields[2]);return
                    time.sleep(.002)
            except BaseException as error:errors.append(error)
        thread=threading.Thread(target=watch);thread.start()
        try:
            answer=self.client.call('session.workspace.cleanup.preview',{'id':s['id'],'target_ref':'refs/heads/main'})
        finally:thread.join(timeout=12)
        self.assertFalse(thread.is_alive());self.assertFalse(errors);self.assertTrue(observed,'Actual owned Git content read was not observed; causal fixture unavailable')
        return s,answer,observed

    def test_root_operation_started_during_real_content_check_refuses_stale_ready(self):
        marker=self.repo/'.git/MERGE_HEAD'
        s,answer,observed=self.during_real_content_check(lambda s:marker.write_text(s['base_commit']+'\n'))
        self.assertTrue(marker.exists());self.assertEqual(answer['kind'],'refused',json.dumps(dict(observed=observed,answer=answer)));self.assertEqual(answer['reason'],'git_operation')
        self.assertFalse(answer['cleanup_authorized']);self.assertFalse(answer['mutation_performed']);self.assertEqual(self.state(s['id']),s)
        marker.unlink();self.assertEqual(self.preview(s)['kind'],'ready')

    def test_late_configured_filter_never_runs_and_requires_manual_inspection(self):
        marker=self.root/'filter-ran';attributes=self.repo/'.git/info/attributes'
        def edit(s):
            self.git('config','filter.previewprobe.clean','/usr/bin/touch '+shlex.quote(str(marker))+'; /bin/cat')
            attributes.write_text('README.md filter=previewprobe\n')
            oid=self.wgit(s,'rev-parse','HEAD:README.md')
            # Same staged tree, deliberately uncached stat data: a content-aware
            # status command would execute the newly configured filter.
            self.wgit(s,'update-index','--cacheinfo','100644,'+oid+',README.md')
        s,answer,observed=self.during_real_content_check(edit)
        self.assertFalse(marker.exists(),json.dumps(dict(observed=observed,answer=answer)))
        self.assertEqual(answer['kind'],'refused');self.assertEqual(answer['reason'],'content_filter');self.assertFalse(answer['cleanup_authorized']);self.assertEqual(self.state(s['id']),s)
        attributes.unlink();self.git('config','--remove-section','filter.previewprobe');self.assertEqual(self.preview(s)['kind'],'ready')

    def test_empty_or_missing_relative_include_changed_after_final_git_read_is_not_ready(self):
        s=self.ended('printf INCLUDED_FILTER_HISTORY');included=self.root/'empty-included-config'
        padding=self.root/'padded-config';padding.write_bytes(b'[include]\n path=empty-included-config\n'+b'# benign inert comment padding\n'*2000000)
        self.git('config','include.path','../../padded-config')
        attributes=self.root/'included-attributes';attributes.write_text('README.md filter=unconfigured-included-driver\n')
        metadata=self.metadata();metadata['padding']={str(i):'x' for i in range(55000)};self.write_state(metadata)
        self.assertLess((self.iso/'state.json').stat().st_size,1048576)
        config=self.repo/'.git/config';original_config=config.read_bytes();identity=(config.stat().st_dev,config.stat().st_ino)
        for missing in [False,True]:
            if missing:included.unlink(missing_ok=True)
            else:included.write_text('# initially no configuration keys\n')
            self.assertEqual(self.preview(s)['kind'],'ready');observed={};errors=[]
            process=self.client.process;request_id='include-after-final-'+str(missing)
            def watch():
                try:
                    seen=set();deadline=time.monotonic()+30
                    while time.monotonic()<deadline:
                        rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                        for row in rows:
                            fields=row.split(None,2)
                            if len(fields)!=3 or fields[1]!=str(process.pid) or RUNTIME_GIT not in fields[2] or LAST_SOURCE_READ not in fields[2] or s['workspace'] not in fields[2]:continue
                            pid=int(fields[0])
                            if pid in seen:continue
                            seen.add(pid)
                            if len(seen)!=2:continue
                            self.assertIsNone(process.poll());observed.update(pid=pid,argv=fields[2],runtime_pid=process.pid)
                            os.kill(process.pid,signal.SIGSTOP);observed['runtime_suspended']=True
                            child_deadline=time.monotonic()+5
                            while time.monotonic()<child_deadline:
                                child=subprocess.run(['ps','-p',str(pid),'-o','pid=,ppid=,stat=,command='],capture_output=True,text=True).stdout.strip()
                                if not child or child.split()[2].startswith('Z'):
                                    observed['terminal_child_identity']=child;break
                                self.assertEqual(child.split()[1],str(process.pid));time.sleep(.002)
                            self.assertIn('terminal_child_identity',observed)
                            included.write_text('[core]\n attributesFile = '+str(attributes)+'\n')
                            observed['include_changed_after_last_git_exit']=True
                            os.kill(process.pid,signal.SIGCONT);observed['runtime_resumed']=True;return
                        time.sleep(.002)
                    raise AssertionError('Actual last workspace attribute-source diagnostic was not observed')
                except BaseException as error:errors.append(error)
            before=self.protected();thread=threading.Thread(target=watch);thread.start();started=time.monotonic()
            try:
                self.request(process,request_id,'session.workspace.cleanup.preview',{'id':s['id'],'target_ref':'refs/heads/main'})
                response=self.client.messages.get(timeout=33)
            finally:
                thread.join(timeout=31)
                if observed.get('runtime_suspended') and not observed.get('runtime_resumed'):os.kill(process.pid,signal.SIGCONT)
            self.assertLess(time.monotonic()-started,31);self.assertFalse(thread.is_alive());self.assertFalse(errors)
            self.assertTrue(observed.get('include_changed_after_last_git_exit'),observed)
            self.assertEqual(response['id'],request_id);answer=response['result']
            self.assertNotEqual(answer['kind'],'ready',json.dumps(dict(missing=missing,observed=observed,answer=answer)))
            self.assertFalse(answer['mutation_performed']);self.assertFalse(answer['cleanup_authorized']);self.assertEqual(self.protected(),before)
            self.assertEqual(config.read_bytes(),original_config);self.assertEqual((config.stat().st_dev,config.stat().st_ino),identity);self.assertEqual(self.state(s['id']),s)
            self.assertEqual(self.preview(s)['reason'],'content_filter')
            included.write_text('# restored empty source\n');self.assertEqual(self.preview(s)['kind'],'ready')

    def test_original_administrative_pointers_changed_after_last_git_read_are_not_ready(self):
        linked=self.root/'registered-linked'
        self.git('worktree','add','-qb','registered',str(linked))
        self.client.close();self.directory=self.root/'linked-state';self.client=runtime.Client(self.directory)
        self.client.call('hello');self.project=self.client.call('project.add',{'path':str(linked)})['id']
        s=self.ended('printf ADMINISTRATIVE_POINTER_HISTORY')
        gitdir=Path(self.wgit(s,'rev-parse','--absolute-git-dir'))
        padding=self.root/'pointer-padded-config';padding.write_bytes(b'# benign inert comment padding\n'*2000000)
        self.git('config','include.path','../../pointer-padded-config')
        attributes=self.root/'pointer-attributes';attributes.write_text('# benign source\n')
        self.git('config','core.attributesFile',str(attributes))
        metadata=self.metadata();metadata['padding']={str(i):'x' for i in range(55000)};self.write_state(metadata)
        self.assertLess((self.iso/'state.json').stat().st_size,1048576)
        unrelated=self.root/'unrelated-repository';subprocess.run(['/usr/bin/git','init','-q',str(unrelated)],check=True)
        def fingerprint(path):
            st=path.stat();return(st.st_dev,st.st_ino,st.st_mode,st.st_size,st.st_mtime_ns,st.st_ctime_ns,hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else None)
        def linked_files():
            return {str(p):fingerprint(p) for p in linked.rglob('*') if p.is_file()}
        cases=[(gitdir/'gitdir',os.fsencode(self.root/'unrelated-backlink/.git')+b'\n'),
               (gitdir/'commondir',b'.././..\n'),
               (linked/'.git',b'gitdir: '+os.fsencode(unrelated/'.git')+b'\n')]
        for index,(pointer,replacement) in enumerate(cases):
            with self.subTest(pointer=str(pointer)):
                original=pointer.read_bytes();pointer_before=fingerprint(pointer);parent_before=fingerprint(pointer.parent)
                self.assertNotEqual(original,replacement);self.assertEqual(self.preview(s)['kind'],'ready')
                before=self.protected();linked_before=linked_files();config_before=fingerprint(self.repo/'.git/config');attributes_before=fingerprint(attributes)
                process=self.client.process;signature=self.signature(process.pid);observed={};errors=[];request_id='pointer-after-final-'+str(index)
                self.assertIsNotNone(signature);self.assertIn(str(self.directory),signature)
                def watch():
                    try:
                        seen=set();deadline=time.monotonic()+30
                        while time.monotonic()<deadline:
                            rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                            for row in rows:
                                fields=row.split(None,2)
                                if len(fields)!=3 or fields[1]!=str(process.pid) or RUNTIME_GIT not in fields[2] or LAST_SOURCE_READ not in fields[2] or s['workspace'] not in fields[2]:continue
                                pid=int(fields[0])
                                if pid in seen:continue
                                seen.add(pid)
                                if len(seen)!=2:continue
                                self.assertIsNone(process.poll());self.assertEqual(self.signature(process.pid),signature)
                                observed.update(pid=pid,argv=fields[2],runtime_signature=signature)
                                os.kill(process.pid,signal.SIGSTOP);observed['runtime_suspended']=True
                                end=time.monotonic()+5
                                while time.monotonic()<end:
                                    child=subprocess.run(['ps','-p',str(pid),'-o','pid=,ppid=,stat=,command='],capture_output=True,text=True).stdout.strip()
                                    if not child or child.split()[2].startswith('Z'):
                                        observed['terminal_child_identity']=child;break
                                    self.assertEqual(child.split()[1],str(process.pid));time.sleep(.002)
                                self.assertIn('terminal_child_identity',observed)
                                pointer.write_bytes(replacement);observed['pointer_changed_after_last_git_exit']=True
                                self.assertEqual(self.signature(process.pid),signature);os.kill(process.pid,signal.SIGCONT);observed['runtime_resumed']=True;return
                            time.sleep(.002)
                        raise AssertionError('Actual last workspace Git diagnostic was not observed')
                    except BaseException as error:errors.append(repr(error))
                thread=threading.Thread(target=watch);thread.start();started=time.monotonic()
                try:
                    try:
                        self.request(process,request_id,'session.workspace.cleanup.preview',{'id':s['id'],'target_ref':'refs/heads/main'})
                        response=self.client.messages.get(timeout=33)
                    finally:
                        thread.join(timeout=31)
                        if observed.get('runtime_suspended') and not observed.get('runtime_resumed'):
                            self.assertIsNone(process.poll());self.assertEqual(self.signature(process.pid),signature);os.kill(process.pid,signal.SIGCONT)
                    self.assertLess(time.monotonic()-started,31);self.assertFalse(thread.is_alive());self.assertFalse(errors,errors)
                    self.assertTrue(observed.get('pointer_changed_after_last_git_exit'),observed);self.assertEqual(response['id'],request_id)
                    answer=response['result'];after=self.protected();linked_after=linked_files()
                    self.assertEqual(before[0],after[0]);self.assertEqual(before[2:4],after[2:4])
                    before_files=dict(before[1]);after_files=dict(after[1]);before_files.pop(str(pointer),None);after_files.pop(str(pointer),None)
                    linked_before.pop(str(pointer),None);linked_after.pop(str(pointer),None)
                    self.assertEqual(before_files,after_files);self.assertEqual(linked_before,linked_after)
                    self.assertEqual(fingerprint(pointer)[:3],pointer_before[:3]);self.assertEqual(fingerprint(pointer.parent),parent_before)
                    self.assertEqual(fingerprint(self.repo/'.git/config'),config_before);self.assertEqual(fingerprint(attributes),attributes_before);self.assertEqual(self.state(s['id']),s)
                    self.assertFalse(answer['mutation_performed']);self.assertFalse(answer['cleanup_authorized'])
                    if pointer.name=='gitdir':self.assertNotEqual(before[4],after[4])
                    else:self.assertEqual(before[4],after[4])
                    fresh=self.preview(s)
                    if pointer.name=='commondir':self.assertEqual(fresh['kind'],'ready')
                    else:self.assertNotEqual(fresh['kind'],'ready')
                    self.assertNotEqual(answer['kind'],'ready',json.dumps(dict(pointer=str(pointer),observed=observed,answer=answer,fresh=fresh)))
                finally:pointer.write_bytes(original)
                self.assertEqual(self.preview(s)['kind'],'ready');self.assertEqual(self.state(s['id']),s)

    def test_significant_source_path_whitespace_is_pinned_and_ambiguous_newlines_are_retained(self):
        s=self.ended('printf SIGNIFICANT_SOURCE_PATH_HISTORY');marker=self.root/'path-filter-ran'
        self.git('config','filter.pathproof.clean','/usr/bin/touch '+shlex.quote(str(marker))+'; /bin/cat')
        # Git var does not escape pathname LF. Removing all trailing LFs would
        # pin a different absent path and allow the actual source to change.
        for suffix in ['\n','\nnext']:
            attributes=self.root/('attribute-source'+suffix);attributes.write_text('# benign source\n')
            self.git('config','core.attributesFile',str(attributes))
            raw=subprocess.check_output(['/usr/bin/git','-C',s['workspace'],'var','GIT_ATTR_GLOBAL'])
            self.assertEqual(raw,os.fsencode(attributes)+b'\n')
            self.assertNotEqual(self.preview(s)['kind'],'ready',repr(suffix))
            self.assertEqual(self.state(s['id']),s);self.assertFalse(marker.exists())
        self.git('config','--unset','core.attributesFile');self.assertEqual(self.preview(s)['kind'],'ready')

        padding=self.root/'path-padded-config';padding.write_bytes(b'# benign inert comment padding\n'*2000000)
        self.git('config','include.path','../../path-padded-config')
        metadata=self.metadata();metadata['padding']={str(i):'x' for i in range(55000)};self.write_state(metadata)
        self.assertLess((self.iso/'state.json').stat().st_size,1048576)
        def fingerprint(path):
            st=path.stat();return(st.st_dev,st.st_ino,st.st_mode,st.st_size,st.st_mtime_ns,st.st_ctime_ns,hashlib.sha256(path.read_bytes()).hexdigest())
        for index,suffix in enumerate([' ','\t','\r']):
            attributes=self.root/('attribute-source'+suffix);attributes.write_text('# benign source\n')
            self.git('config','core.attributesFile',str(attributes));config=self.repo/'.git/config';config_before=fingerprint(config)
            self.assertEqual(self.preview(s)['kind'],'ready',repr(suffix));source_inode=attributes.stat().st_ino
            process=self.client.process;runtime_signature=self.signature(process.pid);observed={};errors=[];request_id='source-path-after-final-'+str(index)
            self.assertIsNotNone(runtime_signature);self.assertIn(str(self.directory),runtime_signature)
            def watch():
                try:
                    seen=set();deadline=time.monotonic()+30
                    while time.monotonic()<deadline:
                        rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                        for row in rows:
                            fields=row.split(None,2)
                            if len(fields)!=3 or fields[1]!=str(process.pid) or RUNTIME_GIT not in fields[2] or LAST_SOURCE_READ not in fields[2] or s['workspace'] not in fields[2]:continue
                            pid=int(fields[0])
                            if pid in seen:continue
                            seen.add(pid)
                            if len(seen)!=2:continue
                            self.assertIsNone(process.poll());self.assertEqual(self.signature(process.pid),runtime_signature)
                            observed.update(pid=pid,argv=fields[2],runtime_signature=runtime_signature)
                            os.kill(process.pid,signal.SIGSTOP);observed['runtime_suspended']=True
                            child_deadline=time.monotonic()+5
                            while time.monotonic()<child_deadline:
                                child=subprocess.run(['ps','-p',str(pid),'-o','pid=,ppid=,stat=,command='],capture_output=True,text=True).stdout.strip()
                                if not child or child.split()[2].startswith('Z'):
                                    observed['terminal_child_identity']=child;break
                                self.assertEqual(child.split()[1],str(process.pid));time.sleep(.002)
                            self.assertIn('terminal_child_identity',observed)
                            attributes.write_text('README.md filter=pathproof\n');observed['actual_source_changed_after_last_git_exit']=True
                            os.kill(process.pid,signal.SIGCONT);observed['runtime_resumed']=True;return
                        time.sleep(.002)
                    raise AssertionError('Actual last workspace source diagnostic was not observed')
                except BaseException as error:errors.append(error)
            before=self.protected();thread=threading.Thread(target=watch);thread.start();started=time.monotonic()
            try:
                self.request(process,request_id,'session.workspace.cleanup.preview',{'id':s['id'],'target_ref':'refs/heads/main'})
                response=self.client.messages.get(timeout=33)
            finally:
                thread.join(timeout=31)
                if observed.get('runtime_suspended') and not observed.get('runtime_resumed'):
                    self.assertIsNone(process.poll());self.assertEqual(self.signature(process.pid),runtime_signature);os.kill(process.pid,signal.SIGCONT)
            self.assertLess(time.monotonic()-started,31);self.assertFalse(thread.is_alive());self.assertFalse(errors)
            self.assertTrue(observed.get('actual_source_changed_after_last_git_exit'),observed);self.assertEqual(response['id'],request_id)
            answer=response['result'];self.assertNotEqual(answer['kind'],'ready',json.dumps(dict(suffix=repr(suffix),observed=observed,answer=answer)))
            self.assertFalse(answer['mutation_performed']);self.assertFalse(answer['cleanup_authorized']);self.assertFalse(marker.exists())
            self.assertEqual(self.protected(),before);self.assertEqual(fingerprint(config),config_before);self.assertEqual(attributes.stat().st_ino,source_inode);self.assertEqual(self.state(s['id']),s)
            self.assertEqual(self.preview(s)['reason'],'content_filter');self.assertFalse(marker.exists())
            attributes.write_text('# restored benign source\n');self.assertEqual(self.preview(s)['kind'],'ready')
        self.git('config','--unset','core.attributesFile')
        # Both default global files are legitimate. LF in their inherited path
        # inputs must not make one pathname look like two complete records.
        before=self.protected()
        for suffix in [' ','\t','\r','\n','\nnext']:
            fixture_home=self.root/('home'+suffix);fixture_xdg=self.root/('xdg'+suffix)
            fixture_home.mkdir();(fixture_xdg/'git').mkdir(parents=True)
            (fixture_home/'.gitconfig').write_text('# benign global home\n');(fixture_xdg/'git/config').write_text('# benign global xdg\n')
            self.client.close()
            with patch.dict(os.environ,{'HOME':str(fixture_home),'XDG_CONFIG_HOME':str(fixture_xdg)}):
                self.client=runtime.Client(self.directory)
            self.client.call('hello');answer=self.preview(s)
            if '\n' in suffix:self.assertNotEqual(answer['kind'],'ready',repr(suffix))
            else:self.assertEqual(answer['kind'],'ready',repr(suffix))
            self.assertEqual(self.state(s['id']),s);self.assertFalse(marker.exists())
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.protected(),before);self.assertEqual(self.preview(s)['kind'],'ready')

    def test_reserved_filter_names_are_never_confused_with_absent_attributes(self):
        s=self.ended('printf RESERVED_FILTER_HISTORY');attributes=self.repo/'.git/info/attributes'
        self.assertEqual(self.preview(s)['kind'],'ready')
        for value in ['unset','unspecified','set','unknown-name','']:
            attributes.write_text('README.md filter='+value+'\n')
            self.assertEqual(self.preview(s)['reason'],'content_filter',value)
            self.assertEqual(self.state(s['id']),s)
        # Git cannot distinguish the negative sentinel from the literal driver
        # name "unset". Cleanup retains both for manual inspection. !filter has
        # no attribute in --all and supports the explicit positive control.
        attributes.write_text('README.md -filter\n');self.assertEqual(self.preview(s)['reason'],'content_filter')
        attributes.write_text('README.md !filter\n');self.assertEqual(self.preview(s)['kind'],'ready')
        attributes.write_text('README.md text\n');self.assertEqual(self.preview(s)['kind'],'ready')

    def test_filter_added_during_final_attribute_diagnostic_never_reports_stale_ready(self):
        attributes=self.repo/'.git/info/attributes';marker=self.root/'late-filter-ran';observed_attribute={}
        self.git('config','filter.initialprobe.clean','/bin/cat');attributes.write_text('* !filter\n')
        config=self.repo/'.git/config';saved=config.read_bytes()
        def edit(s):
            attributes.unlink();os.mkfifo(attributes);deadline=time.monotonic()+3
            while time.monotonic()<deadline:
                rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                match=next((r.split(None,2) for r in rows if len(r.split(None,2))==3 and r.split(None,2)[1]==str(self.client.process.pid) and RUNTIME_GIT in r and 'check-attr -z --stdin --all' in r and s['workspace'] in r),None)
                if match:observed_attribute.update(pid=int(match[0]),argv=match[2]);break
                time.sleep(.002)
            self.assertTrue(observed_attribute,'Final actual owned attribute diagnostic was not observed')
            # Append in place: config inode and common-directory stat remain.
            with config.open('ab') as f:f.write(b'\n[filter "latefinalprobe"]\n\tclean = /usr/bin/touch '+str(marker).encode()+b'; /bin/cat\n')
            deadline=time.monotonic()+2
            while True:
                try:fd=os.open(attributes,os.O_WRONLY|os.O_NONBLOCK);break
                except OSError:
                    if time.monotonic()>=deadline:raise
                    time.sleep(.002)
            os.write(fd,b'README.md filter=latefinalprobe\n');os.close(fd);attributes.unlink();attributes.write_text('README.md filter=latefinalprobe\n')
        s,answer,observed=self.during_real_content_check(edit)
        self.assertNotEqual(answer['kind'],'ready',json.dumps(dict(hash=observed,attribute=observed_attribute,answer=answer)));self.assertFalse(marker.exists());self.assertEqual(self.state(s['id']),s)
        self.assertEqual(self.preview(s)['reason'],'content_filter')
        config.write_bytes(saved);attributes.write_text('* !filter\n');self.assertEqual(self.preview(s)['kind'],'ready')
        # Unknown positive filter names also require manual inspection; no
        # configured-name snapshot may turn them into deletion authority.
        attributes.write_text('README.md filter=unconfigured-name\n');self.assertEqual(self.preview(s)['reason'],'content_filter');self.assertEqual(self.state(s['id']),s);self.assertFalse(marker.exists())
        attributes.write_text('* !filter\n');self.assertEqual(self.preview(s)['kind'],'ready')

    def test_files_changed_during_final_attribute_diagnostic_cannot_report_ready(self):
        attributes=self.repo/'.git/info/attributes';observed_attribute={}
        # Install inert configuration before the preview. Only the final
        # attribute read and workspace bytes change during diagnostics; named
        # HEAD/index/ref/lock evidence remains unchanged in this case.
        self.git('config','filter.finalprobe.clean','/bin/cat');attributes.write_text('* !filter\n')
        def edit(s):
            attributes.unlink();os.mkfifo(attributes)
            deadline=time.monotonic()+3
            while time.monotonic()<deadline:
                rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                match=next((r.split(None,2) for r in rows if len(r.split(None,2))==3 and r.split(None,2)[1]==str(self.client.process.pid) and RUNTIME_GIT in r and 'check-attr -z --stdin --all' in r and s['workspace'] in r),None)
                if match:
                    observed_attribute.update(pid=int(match[0]),argv=match[2]);break
                time.sleep(.002)
            self.assertTrue(observed_attribute,'Final actual owned attribute diagnostic was not observed')
            Path(s['workspace'],'README.md').write_text('late dirty bytes retained\n')
            # Release only this fixture's admitted FIFO reader. The content
            # change happens while the final Git command is demonstrably active.
            deadline=time.monotonic()+2
            while True:
                try:fd=os.open(attributes,os.O_WRONLY|os.O_NONBLOCK);break
                except OSError:
                    if time.monotonic()>=deadline:raise
                    time.sleep(.002)
            os.write(fd,b'* !filter\n');os.close(fd);attributes.unlink();attributes.write_text('* !filter\n')
        s,answer,observed=self.during_real_content_check(edit)
        self.assertEqual(answer['kind'],'unavailable',json.dumps(dict(hash=observed,attribute=observed_attribute,answer=answer)));self.assertIn('changed',answer['message']);self.assertFalse(answer['cleanup_authorized']);self.assertFalse(answer['mutation_performed'])
        self.assertEqual(Path(s['workspace'],'README.md').read_text(),'late dirty bytes retained\n');self.assertEqual(self.state(s['id']),s)
        Path(s['workspace'],'README.md').write_text('fixture\n');attributes.unlink();self.git('config','--remove-section','filter.finalprobe');self.assertEqual(self.preview(s)['kind'],'ready')

if __name__=='__main__':unittest.main()
