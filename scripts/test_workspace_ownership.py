#!/usr/bin/env python3
"""Restricted ISO creation: real Git, private runtimes, no installed providers."""
import json
import os
from pathlib import Path
import shlex
import sqlite3
import subprocess
import time
import unittest
import uuid
from contextlib import contextmanager
import test_runtime as runtime
import test_repository_identity as identity_tests


class OwnershipTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    worktree_binding = identity_tests.RepositoryIdentityTests.worktree_binding
    run_git = identity_tests.RepositoryIdentityTests.run_git

    @property
    def iso(self):
        return self.repo/'.git'/'atlas-iso'

    def metadata(self):
        return json.loads((self.iso/'state.json').read_bytes())

    def write_state(self, value):
        self.iso.mkdir(exist_ok=True)
        data=json.dumps(value).encode()
        (self.iso/'state.json').write_bytes(data)
        return data

    def empty_state(self):
        import hashlib
        return dict(schema_version=2,repo_id=hashlib.sha256(str(self.repo).encode()).hexdigest(),last_modified='2026-01-01T00:00:00Z',active_worktrees={},stale_worktrees={},port_leases={},future={'opaque':[1,2]})

    @contextmanager
    def git_fault(self, action):
        """Only this private runtime inherits a wrapper; parent/user Git unchanged."""
        self.client.close()
        directory=self.root/'private-git-bin';directory.mkdir(exist_ok=True)
        executable=directory/'git'
        executable.write_text('#!/bin/sh\nif [ "$1" = worktree ] && [ "$2" = add ]; then\n'+action+'\nfi\nexec /usr/bin/git "$@"\n')
        executable.chmod(0o755)
        previous=os.environ.get('PATH','')
        try:
            os.environ['PATH']=str(directory)+os.pathsep+previous
            self.client=runtime.Client(self.directory);self.client.call('hello')
        finally:
            os.environ['PATH']=previous
        try:
            yield
        finally:
            self.client.close()
            # Client construction starts a process; hello proves startup has
            # finished before callers open/close direct fixture SQLite handles.
            self.client=runtime.Client(self.directory);self.client.call('hello')

    def test_new_owner_is_exact_and_survives_stop_restart(self):
        session,_=self.launch('printf owner-retained; sleep 90')
        running=self.wait_state(session['id'],{'running'})
        metadata=self.metadata();entry=metadata['active_worktrees'][running['branch']]
        owner=entry['atlas_owner']
        self.assertEqual(owner['version'],1)
        self.assertEqual(owner['session_id'],running['id'])
        self.assertEqual(owner['project_id'],self.project)
        self.assertEqual(owner['path'],running['workspace'])
        self.assertEqual(owner['branch'],running['branch'])
        self.assertEqual(owner['base_commit'],running['base_commit'])
        self.assertEqual(owner['root']['path'],str(self.repo))
        self.assertEqual(owner['common']['path'],str(self.repo/'.git'))
        self.assertEqual(owner['data']['path'],str(self.directory))
        for key,path in [('root',self.repo),('common',self.repo/'.git'),('data',self.directory)]:
            self.assertEqual((owner[key]['device'],owner[key]['inode']),(path.stat().st_dev,path.stat().st_ino))
        self.assertNotEqual(entry['session_uuid'],running['id'])
        self.assertEqual(entry['state'],'Locked')
        self.assertIn('locked',self.git('worktree','list','--porcelain'))
        self.client.call('session.stop',{'id':running['id']});self.wait_state(running['id'],{'stopped'})
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.state(running['id'])['base_commit'],running['base_commit'])
        self.assertIn(b'owner-retained',self.output(running['id']))
        self.assertEqual(self.metadata(),metadata)
        self.assertEqual(self.git('status','--porcelain'),'')

    def test_no_ttl_lease_or_orphan_sweeps_and_unknown_fields_survive(self):
        value=self.empty_state();branch='retained-old'
        value['active_worktrees'][branch]=dict(path=str(self.root/'missing-retained'),branch=branch,base_commit=self.git('rev-parse','HEAD'),state='Locked',created_at='2020-01-01T00:00:00Z',last_activity=None,creator_pid=99999999,creator_name='Legacy',session_uuid=str(uuid.uuid4()),adapter=None,setup_complete=False,port=None,future_entry={'keep':True})
        value['stale_worktrees']['expired']=dict(original_path=str(self.root/'old'),branch='expired',base_commit=self.git('rev-parse','HEAD'),creator_name='',session_uuid=str(uuid.uuid4()),port=None,last_activity=None,eviction_reason='',evicted_at='2020-01-01T00:00:00Z',expires_at='2020-01-02T00:00:00Z',future_stale={'keep':True})
        value['port_leases']['expired']=dict(port=3150,branch='expired',session_uuid=str(uuid.uuid4()),pid=99999999,created_at='2020-01-01T00:00:00Z',expires_at='2020-01-02T00:00:00Z',status='active')
        self.write_state(value)
        session,_=self.launch();self.wait_state(session['id'],{'exited'})
        after=self.metadata()
        for bucket in ['stale_worktrees','port_leases','future']:
            self.assertEqual(after[bucket],value[bucket])
        self.assertEqual(after['active_worktrees'][branch],value['active_worktrees'][branch])

    def test_future_owner_and_lifecycle_refuse_without_rewrite(self):
        session,_=self.launch();ended=self.wait_state(session['id'],{'exited'})
        initial=self.metadata()
        for mutation in ['owner_version','lifecycle','base']:
            value=json.loads(json.dumps(initial));entry=value['active_worktrees'][ended['branch']]
            if mutation=='owner_version':entry['atlas_owner']['version']=99
            if mutation=='lifecycle':entry['state']='FutureLive'
            if mutation=='base':entry['atlas_owner']['base_commit']='b'*40
            data=self.write_state(value);new,_=self.launch();self.wait_state(new['id'],{'failed'})
            self.assertEqual((self.iso/'state.json').read_bytes(),data)
            self.assertFalse(Path(new['workspace']).exists())
            self.assertIn(b'hello',self.output(ended['id']))

    def test_oversized_valid_json_refuses_and_retains_exact_bytes(self):
        value=self.empty_state();value['future_padding']='x'*(1024*1024)
        data=self.write_state(value);session,_=self.launch();self.wait_state(session['id'],{'failed'})
        self.assertEqual((self.iso/'state.json').read_bytes(),data)
        self.assertFalse(Path(session['workspace']).exists())

    def test_state_home_symlink_never_writes_external_directory(self):
        external=self.root/'unrelated';external.mkdir();(external/'sentinel').write_bytes(b'keep')
        self.iso.symlink_to(external,target_is_directory=True)
        session,_=self.launch();self.wait_state(session['id'],{'failed'})
        self.assertEqual(sorted(p.name for p in external.iterdir()),['sentinel'])
        self.assertEqual((external/'sentinel').read_bytes(),b'keep')
        self.assertFalse(Path(session['workspace']).exists())

    def test_invalid_state_shapes_and_versions_refuse_without_rewrite(self):
        for value in [None,[],{'unknown_only':1},{'schema_version':'99'},{'version':1,'worktrees':'wrong'},{'schema_version':2,'version':1,'active_worktrees':{}},{'schema_version':2,'repo_id':'missing-map','last_modified':'2026-01-01T00:00:00Z'}]:
            data=self.write_state(value);session,_=self.launch();self.wait_state(session['id'],{'failed'})
            self.assertEqual((self.iso/'state.json').read_bytes(),data)
            self.assertFalse(Path(session['workspace']).exists())
        self.assertEqual(self.git('status','--porcelain'),'')

    def test_supported_v1_preserves_unknown_fields_and_legacy_entries(self):
        value=self.empty_state();branch='legacy-v1'
        entry=dict(path=str(self.root/'retained-v1'),branch=branch,base_commit=self.git('rev-parse','HEAD'),state='Locked',created_at='2020-01-01T00:00:00Z',last_activity=None,creator_pid=99999999,creator_name='Legacy',session_uuid=str(uuid.uuid4()),adapter=None,setup_complete=False,port=None,future_entry={'keep':True})
        value=dict(version=1,repo_id=value['repo_id'],worktrees={branch:entry},future_v1={'opaque':7})
        self.write_state(value);session,_=self.launch();self.wait_state(session['id'],{'exited'})
        after=self.metadata();self.assertEqual(after['schema_version'],2)
        self.assertEqual(after['active_worktrees'][branch],entry)
        self.assertEqual(after['future_v1'],{'opaque':7})

    def test_state_file_symlink_never_rewrites_external_metadata(self):
        external=self.root/'unrelated.json';external.write_text(json.dumps(self.empty_state()));before=external.read_bytes()
        self.iso.mkdir();(self.iso/'state.json').symlink_to(external)
        session,_=self.launch();self.wait_state(session['id'],{'failed'})
        self.assertTrue((self.iso/'state.json').is_symlink())
        self.assertEqual(external.read_bytes(),before)
        self.assertFalse(Path(session['workspace']).exists())

    def test_temp_symlink_never_overwrites_external_file(self):
        self.write_state(self.empty_state());before=(self.iso/'state.json').read_bytes()
        external=self.root/'unrelated-temp';external.write_bytes(b'keep')
        (self.iso/'state.json.tmp').symlink_to(external)
        session,_=self.launch();self.wait_state(session['id'],{'failed'})
        self.assertEqual(external.read_bytes(),b'keep')
        self.assertTrue((self.iso/'state.json.tmp').is_symlink())
        self.assertEqual((self.iso/'state.json').read_bytes(),before)

    def test_failed_git_add_retains_creating_owner_and_partial_path(self):
        # Git's target is $3 with the restricted --lock/--reason options omitted
        # from indexing; discover the absolute target argument without guessing.
        action='for arg in "$@"; do case "$arg" in '+shlex.quote(str(self.directory/'workspaces'))+'/*) mkdir -p "$arg"; printf partial > "$arg/retain-me";; esac; done\nprintf intentional-failed-add >&2\nexit 57'
        with self.git_fault(action):
            session,_=self.launch();failed=self.wait_state(session['id'],{'failed'})
            self.assertEqual((Path(failed['workspace'])/'retain-me').read_bytes(),b'partial')
            self.assertIn(failed['branch'],self.metadata()['active_worktrees'])
            entry=self.metadata()['active_worktrees'][failed['branch']]
            self.assertEqual(entry['state'],'Creating')
            self.assertEqual(entry['atlas_owner']['session_id'],failed['id'])
            self.assertEqual(entry['base_commit'],self.git('rev-parse','HEAD'))
            self.assertEqual(self.git('status','--porcelain'),'')

    def test_final_persistence_failure_retains_locked_materialization_and_intent(self):
        action='/usr/bin/git "$@" || exit $?\nprintf retain-temp > '+shlex.quote(str(self.iso/'state.json.tmp'))+'\nexit 0'
        with self.git_fault(action):
            session,_=self.launch();failed=self.wait_state(session['id'],{'failed'})
            self.assertTrue((Path(failed['workspace'])/'README.md').exists())
            entry=self.metadata()['active_worktrees'][failed['branch']]
            self.assertEqual(entry['state'],'Creating')
            self.assertEqual(entry['atlas_owner']['session_id'],failed['id'])
            self.assertIn('locked',self.git('worktree','list','--porcelain'))
            self.assertEqual((self.iso/'state.json.tmp').read_bytes(),b'retain-temp')
            self.assertEqual(self.git('status','--porcelain'),'')

    def test_two_concurrent_private_creations_keep_distinct_owners(self):
        first,_=self.launch('printf first; sleep 90');second,_=self.launch('printf second; sleep 90')
        a=self.wait_state(first['id'],{'running'});b=self.wait_state(second['id'],{'running'})
        value=self.metadata()
        for session in [a,b]:
            owner=value['active_worktrees'][session['branch']]['atlas_owner']
            self.assertEqual(owner['session_id'],session['id'])
            self.assertEqual(owner['base_commit'],session['base_commit'])
        self.assertNotEqual(a['workspace'],b['workspace'])
        self.client.call('session.stop',{'id':a['id']});self.wait_state(a['id'],{'stopped'})
        self.assertEqual(self.state(b['id'])['state'],'running')
        self.assertEqual(self.git('status','--porcelain'),'')

    def test_supervisor_rechecks_frozen_owner_before_provider_probes(self):
        session,_=self.launch();ended=self.wait_state(session['id'],{'exited'})
        with sqlite3.connect(self.directory/'atlas.sqlite3') as db:
            repository=json.loads(db.execute('SELECT value FROM metadata WHERE key=?',('repository_identity:'+self.project,)).fetchone()[0])
        worktree=self.worktree_binding(ended);initial=self.metadata();owner=initial['active_worktrees'][ended['branch']]['atlas_owner']
        marker=self.root/'all-provider-invocations';program=self.root/'fake-claude'
        program.write_text('#!/bin/sh\nprintf invoked >> '+shlex.quote(str(marker))+'\nprintf fixture-help\n');program.chmod(0o755)
        spec=dict(ended,program=str(program),args=[],provider='Claude Code',integration='claude_hooks',repository_identity=repository,worktree_identity=worktree,git_common_dir=repository['common']['path'],atlas_owner_record=owner)
        # A valid paired control reaches the provider's help probe; no paid provider.
        self.supervise(spec,marker)
        self.assertTrue(marker.exists());marker.unlink()
        for mutation in ['missing','future','creating']:
            value=json.loads(json.dumps(initial));entry=value['active_worktrees'][ended['branch']]
            if mutation=='missing':del entry['atlas_owner']
            if mutation=='future':entry['atlas_owner']['version']=99
            if mutation=='creating':entry['state']='Creating'
            before=self.write_state(value)
            self.assertNotEqual(self.supervise(spec,marker),0)
            self.assertFalse(marker.exists())
            self.assertEqual((self.iso/'state.json').read_bytes(),before)
        self.write_state(initial);retained=self.iso.with_name('retained-iso');self.iso.rename(retained)
        self.assertNotEqual(self.supervise(spec,marker),0);self.assertFalse(marker.exists());self.assertFalse(self.iso.exists())

    @staticmethod
    def supervise(spec,marker):
        """Runs a supervisor on `spec` with its control pipe open, as the runtime
        keeps it, until it exits or `marker` (a provider invocation) appears;
        its exit status. Since SK2b the supervisor reads the pipe from the
        start, and a pipe closed before the agent runs is a parent gone: it
        exits 0 without checking anything further, and nothing starts."""
        process=subprocess.Popen([str(runtime.BINARY),'supervise'],stdin=subprocess.PIPE,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        try:
            process.stdin.write(json.dumps(spec).encode()+b'\n');process.stdin.flush()
            deadline=time.monotonic()+15
            while not marker.exists() and process.poll() is None and time.monotonic()<deadline:time.sleep(.05)
        finally:
            process.stdin.close()
            try:process.wait(timeout=10)
            except subprocess.TimeoutExpired:process.kill();process.wait()
        return process.returncode

    def test_owner_mutation_during_provider_probe_prevents_pty_spawn(self):
        session,_=self.launch();ended=self.wait_state(session['id'],{'exited'})
        with sqlite3.connect(self.directory/'atlas.sqlite3') as db:
            repository=json.loads(db.execute('SELECT value FROM metadata WHERE key=?',('repository_identity:'+self.project,)).fetchone()[0])
        worktree=self.worktree_binding(ended);initial=self.metadata();owner=initial['active_worktrees'][ended['branch']]['atlas_owner'];statepath=self.iso/'state.json'
        locked=Path(worktree['git_dir']['path'])/'locked';lockbytes=locked.read_bytes()
        for mutation in ['valid','remove','future','unlocked_before','unlock']:
            locked.write_bytes(lockbytes)
            self.write_state(initial);modified=json.loads(json.dumps(initial))
            if mutation=='remove':del modified['active_worktrees'][ended['branch']]['atlas_owner']
            if mutation=='future':modified['active_worktrees'][ended['branch']]['atlas_owner']['version']=99
            replacement=self.root/('replacement-'+mutation+'.json');replacement.write_text(json.dumps(modified))
            launched=self.root/('launch-'+mutation);probed=self.root/('probe-'+mutation);program=self.root/('claude-'+mutation)
            action=('rm '+shlex.quote(str(locked))+'\n') if mutation=='unlock' else ''
            program.write_text('#!/bin/sh\nif [ "$1" = --version ]; then\n'+action+'cp '+shlex.quote(str(replacement))+' '+shlex.quote(str(statepath))+'\nprintf probe > '+shlex.quote(str(probed))+'\nprintf "2.1.289 (Claude Code)"\nexit 0\nfi\nprintf launched > '+shlex.quote(str(launched))+'\n');program.chmod(0o755)
            spec=dict(ended,program=str(program),args=[],provider='Claude Code',integration='claude_hooks',repository_identity=repository,worktree_identity=worktree,git_common_dir=repository['common']['path'],atlas_owner_record=owner)
            if mutation=='unlocked_before':locked.unlink()
            process=subprocess.Popen([str(runtime.BINARY),'supervise'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
            try:
                process.stdin.write(json.dumps(spec).encode()+b'\n');process.stdin.flush()
                deadline=time.monotonic()+5
                while process.poll() is None and not launched.exists() and time.monotonic()<deadline:time.sleep(.02)
                process.stdin.close();process.wait(timeout=8)
                out=process.stdout.read();err=process.stderr.read()
                self.assertEqual(probed.exists(),mutation!='unlocked_before',(mutation,out,err))
                self.assertEqual(launched.exists(),mutation=='valid',(mutation,out,err))
                if mutation!='valid':
                    self.assertNotEqual(process.returncode,0)
                    self.assertNotIn(b'"kind":"started"',out)
                    self.assertEqual(json.loads(statepath.read_bytes()),modified)
                    if mutation in ['unlocked_before','unlock']:
                        self.assertFalse(locked.exists())
                        self.assertIn(b'no longer locked in Git',err)
            finally:
                if process.poll() is None:process.kill();process.wait()
                for stream in [process.stdin,process.stdout,process.stderr]:stream.close()
        self.assertEqual(self.state(ended['id'])['base_commit'],ended['base_commit'])
        self.assertEqual(self.git('status','--porcelain'),'')

    @unittest.skipUnless(os.environ.get('ATLAS_PREVIOUS_OWNERSHIP_RUNTIME'),'actual reviewed pre-owner archive required')
    def test_actual_legacy_upgrade_and_downgrade_keep_owner_baseline_history(self):
        current=runtime.BINARY;previous=Path(os.environ['ATLAS_PREVIOUS_OWNERSHIP_RUNTIME'])
        self.client.close()
        try:
            runtime.BINARY=previous;self.client=runtime.Client(self.directory);self.client.call('hello')
            legacy,_=self.launch('printf legacy-retained');old=self.wait_state(legacy['id'],{'exited'})
            old_entry=self.metadata()['active_worktrees'][old['branch']]
            self.assertNotIn('atlas_owner',old_entry)
            self.client.close();runtime.BINARY=current;self.client=runtime.Client(self.directory);self.client.call('hello')
            self.assertEqual(self.state(old['id'])['base_commit'],old['base_commit'])
            self.assertIn(b'legacy-retained',self.output(old['id']))
            new,_=self.launch('printf new-retained');ended=self.wait_state(new['id'],{'exited'})
            self.assertEqual(self.metadata()['active_worktrees'][old['branch']],old_entry)
            owned_entry=self.metadata()['active_worktrees'][ended['branch']]
            self.assertEqual(owned_entry['atlas_owner']['session_id'],ended['id'])
            self.client.close();runtime.BINARY=previous;self.client=runtime.Client(self.directory);self.client.call('hello')
            self.assertEqual(self.state(ended['id'])['base_commit'],ended['base_commit'])
            self.assertIn(b'new-retained',self.output(ended['id']))
            self.client.close()
        finally:
            runtime.BINARY=current
        self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.metadata()['active_worktrees'][ended['branch']],owned_entry)
        self.assertEqual(self.metadata()['active_worktrees'][old['branch']],old_entry)
        self.assertIn(b'legacy-retained',self.output(old['id']))


if __name__=='__main__':
    unittest.main()
