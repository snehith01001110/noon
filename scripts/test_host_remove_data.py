#!/usr/bin/env python3
"""SH5: explicit removal owns its lock and never races a new installation."""
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest
import test_runtime as runtime

class HostRemovalTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='noon-remove-host-')
        self.root = Path(self.temp.name).resolve(); self.home = self.root/'home'; self.home.mkdir()
        self.install = self.home/'.noon'; self.data = self.install/'data'
        self.env = dict(os.environ, HOME=str(self.home))
        self.client = runtime.Client(self.data, env=self.env)
        self.client.call('hello')
        self.sentinel = self.root/'keep'; self.sentinel.write_text('outside installation')
    def tearDown(self):
        if self.client is not None:self.client.close()
        self.temp.cleanup()
    def close(self):
        self.client.close(); self.client = None
    def remove(self):
        return subprocess.run([str(runtime.BINARY),'remove-host-data'],env=self.env,capture_output=True,text=True,timeout=10)
    def test_a_live_helper_lock_refuses_removal_and_preserves_data(self):
        result = self.remove()
        self.assertEqual(result.returncode,75,result.stderr)
        self.assertTrue((self.data/'atlas.sqlite3').is_file())
        self.assertIsInstance(self.client.call('snapshot'),dict)
    def test_empty_stopped_installation_is_removed_without_touching_siblings(self):
        self.close(); (self.install/'install.sh').write_text('fixture helper')
        result = self.remove();self.assertEqual(result.returncode,0,result.stderr)
        self.assertFalse(self.install.exists());self.assertEqual(self.sentinel.read_text(),'outside installation')
        self.assertEqual(self.remove().returncode,0)
    def test_retained_workspace_and_project_refusals_keep_every_byte(self):
        repo=self.root/'repo';repo.mkdir()
        def git(*args):subprocess.run(['/usr/bin/git','-C',str(repo),*args],check=True,capture_output=True)
        git('init','-q','-b','main');(repo/'file').write_text('keep project')
        git('add','file');git('-c','user.name=Fixture','-c','user.email=fixture@example.invalid','commit','-qm','fixture')
        project=self.client.call('project.add',{'path':str(repo)})['id']
        self.close();result=self.remove();self.assertNotEqual(result.returncode,0)
        self.assertEqual((repo/'file').read_text(),'keep project');self.assertTrue(self.install.exists())
        self.client=runtime.Client(self.data,env=self.env)
        self.client.call('project.remove',{'id':project});self.close()
        workspace=self.data/'workspaces'/'retained';workspace.mkdir(parents=True)
        (workspace/'uncommitted').write_text('keep every byte')
        result=self.remove();self.assertNotEqual(result.returncode,0)
        self.assertEqual((workspace/'uncommitted').read_text(),'keep every byte')
    def test_a_linked_installation_is_refused(self):
        self.close();backup=self.home/'old-noon';self.install.rename(backup)
        outside=self.root/'unrelated';outside.mkdir();(outside/'keep').write_text('keep')
        self.install.symlink_to(outside,target_is_directory=True)
        self.assertNotEqual(self.remove().returncode,0)
        self.assertEqual((outside/'keep').read_text(),'keep')
    def test_interrupted_old_removal_cannot_delete_a_new_installation(self):
        self.close();scratch=self.install/'fixture-scratch';scratch.mkdir()
        for number in range(5000):(scratch/str(number)).write_bytes(b'fixture')
        process=subprocess.Popen([str(runtime.BINARY),'remove-host-data'],env=self.env,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
        try:
            deadline=time.monotonic()+5;moved=[]
            while time.monotonic()<deadline and process.poll() is None:
                moved=list(self.home.glob('.noon-removing-*'))
                if moved:break
                time.sleep(.001)
            self.assertTrue(moved,'Removal completed before its interruption point could be observed')
            process.send_signal(signal.SIGSTOP)
            self.install.mkdir(exist_ok=True);fresh=self.install/'new-owner';fresh.write_text('new installation')
            process.kill();process.wait(timeout=5)
            self.assertEqual(fresh.read_text(),'new installation')
            self.assertEqual(self.sentinel.read_text(),'outside installation')
        finally:
            if process.poll() is None:process.kill();process.wait(timeout=5)
            process.stdout.close();process.stderr.close()

if __name__=='__main__':unittest.main()
