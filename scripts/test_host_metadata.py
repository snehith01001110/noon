#!/usr/bin/env python3
"""SH4: names and folder presence are owned by the runtime's filesystem."""
import json
import os
from pathlib import Path
import unittest
import uuid
import test_runtime as runtime

class HostMetadataTests(unittest.TestCase):
    setUp=runtime.RuntimeTests.setUp
    tearDown=runtime.RuntimeTests.tearDown
    git=runtime.RuntimeTests.git
    def test_folder_presence_tracks_the_runtime_repository(self):
        def project(): return next(x for x in self.client.call('snapshot')['projects'] if x['id']==self.project)
        self.assertIsInstance(self.client.call('logs.tail'),dict)
        self.assertTrue(project()['folder_present'])
        moved=self.repo.with_name('moved-fixture')
        self.repo.rename(moved)
        self.assertFalse(project()['folder_present'])
        moved.rename(self.repo)
        self.assertTrue(project()['folder_present'])
    def test_agent_names_are_atomic_private_and_survive_restart(self):
        self.assertIn('agent_identities_v1',self.client.call('hello')['capabilities'])
        agent={'sessionID':str(uuid.uuid4()),'slot':1,'name':'Fixture agent'}
        self.assertTrue(self.client.call('agents.identities.set',{'agents':[agent]})['saved'])
        file=self.directory/'agent-identities-v1.json';before=file.read_bytes()
        self.assertEqual(json.loads(before),{'schemaVersion':1,'agents':[agent]})
        self.assertEqual(file.stat().st_mode&0o777,0o600)
        for agents in ([agent,agent],[dict(agent,name='x'*161)],[dict(agent,slot=0)],[dict(agent,name='bad\nname')]):
            self.client.call('agents.identities.set',{'agents':agents},error=True)
            self.assertEqual(file.read_bytes(),before)
        self.client.close();self.client=runtime.Client(self.directory)
        self.assertEqual(file.read_bytes(),before)
        self.assertTrue(self.client.call('agents.identities.set',{'agents':[]})['saved'])
        self.assertEqual(json.loads(file.read_bytes())['agents'],[])
    def test_symlink_target_is_not_followed(self):
        file=self.directory/'agent-identities-v1.json';target=self.root/'untouched'
        target.write_text('keep me');file.symlink_to(target)
        self.client.call('agents.identities.set',{'agents':[]})
        self.assertEqual(target.read_text(),'keep me');self.assertFalse(file.is_symlink())

if __name__=='__main__': unittest.main()
