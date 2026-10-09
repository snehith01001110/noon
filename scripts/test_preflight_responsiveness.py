#!/usr/bin/env python3
"""Preflight's first Git read must not block controls in a private runtime."""
import base64
import json
import os
from pathlib import Path
import queue
import subprocess
import time
import unittest

import test_runtime as runtime
import test_inspection_shutdown as shutdown


class PreflightResponsivenessTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    ended = shutdown.InspectionShutdownTests.ended
    binding = shutdown.InspectionShutdownTests.binding
    fingerprint = shutdown.InspectionShutdownTests.fingerprint
    signature = shutdown.InspectionShutdownTests.signature
    request = shutdown.InspectionShutdownTests.request
    unblock = shutdown.InspectionShutdownTests.unblock
    assert_gone = shutdown.InspectionShutdownTests.assert_gone

    def hold_initial_preflight(self, session):
        config=self.repo/'.git/config';saved=config.read_bytes();config.unlink();os.mkfifo(config)
        try:
            self.request(self.client.process,'held-initial-preflight','session.integration.preflight',{'id':session['id']})
            deadline=time.monotonic()+2;children=[]
            while time.monotonic()<deadline:
                rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                children=[int(r.split()[0]) for r in rows if len(r.split(None,2))==3 and r.split(None,2)[1]==str(self.client.process.pid) and '/usr/bin/git' in r and str(self.repo) in r and '--get-regexp' in r]
                if children:break
                time.sleep(.01)
            self.assertEqual(len(children),1)
            owned={pid:self.signature(pid) for pid in children}
            self.assertTrue(all(owned.values()))
            self.responses=[];self.controls=0
            return (config,saved,owned)
        except BaseException:
            fd=os.open(config,os.O_RDWR|os.O_NONBLOCK);config.unlink();config.write_bytes(saved);os.close(fd)
            raise

    def control(self, method, params=None):
        self.controls+=1;identity='control-'+str(self.controls)
        self.request(self.client.process,identity,method,params)
        while True:
            reply=self.client.messages.get(timeout=12)
            self.assertIsNotNone(reply)
            if reply['id']==identity:
                self.assertNotIn('error',reply)
                return reply['result']
            self.responses.append(reply)

    def test_initial_preflight_read_does_not_delay_hello_or_shutdown(self):
        session=self.ended('printf PREFLIGHT_HISTORY');before=self.fingerprint(session)
        blocked=self.hold_initial_preflight(session)
        try:
            start=time.monotonic()
            self.request(self.client.process,'hello-while-initial-held','hello')
            self.request(self.client.process,'shutdown-while-initial-held','shutdown')
            self.assertEqual(self.client.process.wait(timeout=8),0)
            replies=[]
            while True:
                reply=self.client.messages.get(timeout=2)
                if reply is None:break
                replies.append(reply)
            self.assertEqual({r['id'] for r in replies if 'result' in r},{'hello-while-initial-held','shutdown-while-initial-held'})
            self.assertLess(time.monotonic()-start,2,'Initial preflight validation stalled the control loop')
            self.assert_gone(blocked[2])
        finally:self.unblock(blocked)
        self.assertEqual(self.fingerprint(session),before)
        self.client.close();self.client=runtime.Client(self.directory)
        self.assertEqual(self.state(session['id']),session)
        self.assertEqual(self.fingerprint(session),before)

    def test_initial_preflight_read_keeps_input_and_stop_responsive(self):
        first,_=self.launch('printf "PREFLIGHT_FIRST_PID=%s\\n" "$$"; while IFS= read -r line; do printf "PREFLIGHT_REPLY=%s\\n" "$line"; done')
        first=self.wait_state(first['id'],{'running'})
        second,_=self.launch('printf "PREFLIGHT_OTHER_PID=%s\\n" "$$"; while IFS= read -r line; do printf "OTHER_REPLY=%s\\n" "$line"; done')
        second=self.wait_state(second['id'],{'running'})
        deadline=time.monotonic()+3
        while b'PREFLIGHT_OTHER_PID=' not in self.output(second['id']) and time.monotonic()<deadline:time.sleep(.02)
        pid=int(self.output(second['id']).split(b'PREFLIGHT_OTHER_PID=')[1].split()[0]);before=self.signature(pid)
        proofs={s['id']:self.binding(s) for s in (first,second)}
        blocked=self.hold_initial_preflight(first)
        try:
            start=time.monotonic();self.control('hello');self.assertLess(time.monotonic()-start,2)
            self.control('session.input',{'id':first['id'],'data':base64.b64encode(b'preflight-held-input\n').decode()})
            deadline=time.monotonic()+2
            while True:
                page=self.control('session.output',{'id':first['id'],'after':0})
                out=b''.join(base64.b64decode(c['data']) for c in page['chunks'])
                if b'PREFLIGHT_REPLY=preflight-held-input' in out:break
                self.assertLess(time.monotonic(),deadline)
                time.sleep(.02)
            self.assertEqual(out.count(b'PREFLIGHT_REPLY=preflight-held-input'),1)
            start=time.monotonic();self.control('session.stop',{'id':first['id']});self.assertLess(time.monotonic()-start,2)
            self.assertEqual(self.signature(pid),before)
            snap=self.control('snapshot');self.assertEqual(next(s for s in snap['sessions'] if s['id']==second['id']),second)
        finally:
            self.unblock(blocked)
            # Resolve the asynchronous inspection before using the baseline
            # synchronous fixture Client again; either a retained conflict or
            # a normal advisory preflight result is valid after explicit Stop.
            if not any(r['id']=='held-initial-preflight' for r in self.responses):
                reply=self.client.messages.get(timeout=12);self.assertEqual(reply['id'],'held-initial-preflight');self.responses.append(reply)
        stopped=self.wait_state(first['id'],{'stopped'})
        for session in (stopped,second):
            self.assertEqual(self.binding(session),proofs[session['id']])
        for key in ('id','workspace','branch','base_commit','created_at'):
            self.assertEqual(stopped[key],first[key])
        self.assertEqual(self.signature(pid),before);self.assertEqual(self.state(second['id']),second)
        self.client.call('session.input',{'id':second['id'],'data':base64.b64encode(b'other-after-preflight\n').decode()})
        deadline=time.monotonic()+2
        while b'OTHER_REPLY=other-after-preflight' not in self.output(second['id']) and time.monotonic()<deadline:time.sleep(.02)
        self.assertEqual(self.output(second['id']).count(b'OTHER_REPLY=other-after-preflight'),1)
        self.assertEqual(self.git('status','--porcelain'),'')


if __name__=='__main__':unittest.main()
