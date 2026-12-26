#!/usr/bin/env python3
"""Owned read-only diagnostics end with a private runtime; real Git/FIFO fixtures."""
import base64
from contextlib import closing
import fcntl
import json
import os
from pathlib import Path
import signal
import sqlite3
import subprocess
import time
import unittest

import test_runtime as runtime
import test_workspace_inspection as inspection


class InspectionShutdownTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state
    output = runtime.RuntimeTests.output
    ended = inspection.WorkspaceInspectionTests.ended
    binding = inspection.WorkspaceInspectionTests.binding

    def fingerprint(self, session):
        with closing(sqlite3.connect(self.directory/'atlas.sqlite3')) as db, db:
            stored = db.execute('SELECT data FROM sessions WHERE id=?', (session['id'],)).fetchone()[0]
            output = db.execute('SELECT seq,bytes FROM output WHERE session_id=? ORDER BY seq', (session['id'],)).fetchall()
            proof = db.execute('SELECT value FROM metadata WHERE key=?', ('worktree_identity:'+session['id'],)).fetchone()
        return (stored, output, proof, (self.repo/'.git/atlas-iso/state.json').read_bytes(), self.git('rev-parse','HEAD'), self.git('status','--porcelain'))

    def request(self, process, identity, method, params=None):
        process.stdin.write(json.dumps(dict(version=1,id=identity,method=method,params=params or {})).encode()+b'\n')
        process.stdin.flush()

    def signature(self, pid):
        result=subprocess.run(['ps','-p',str(pid),'-o','pid=,lstart=,command='],capture_output=True,text=True)
        return result.stdout.strip() if result.returncode==0 else None

    def block(self, process, session, duplicate=False):
        config=self.repo/'.git/config';saved=config.read_bytes();config.unlink();os.mkfifo(config)
        identities=['same-request','same-request'] if duplicate else ['blocked-project','blocked-workspace']
        try:
            self.request(process,identities[0],'project.repository.status',{'id':self.project})
            self.request(process,identities[1],'session.workspace.inspect',{'id':session['id']})
            deadline=time.monotonic()+3;children=[]
            while time.monotonic()<deadline:
                rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                children=[int(r.split()[0]) for r in rows if len(r.split(None,2))==3 and r.split(None,2)[1]==str(process.pid) and '/usr/bin/git' in r.split(None,2)[2] and str(self.repo) in r and '--get-regexp' in r]
                if len(children)==2:break
                time.sleep(.02)
            self.assertEqual(len(children),2)
            owned={pid:self.signature(pid) for pid in children}
            for pid in children:
                self.assertIsNotNone(owned[pid])
                self.assertEqual(int(subprocess.check_output(['ps','-p',str(pid),'-o','pgid='],text=True)),pid)
            return (config,saved,owned)
        except BaseException:
            fd=os.open(config,os.O_RDWR|os.O_NONBLOCK);config.unlink();config.write_bytes(saved);os.close(fd)
            raise

    def unblock(self, blocked):
        config,saved,owned=blocked
        fd=os.open(config,os.O_RDWR|os.O_NONBLOCK);config.unlink();config.write_bytes(saved);os.close(fd)
        deadline=time.monotonic()+3
        while any(self.signature(pid)==sig for pid,sig in owned.items()) and time.monotonic()<deadline:time.sleep(.02)
        # A failing-before fixture may have proven an orphan. Terminate only its
        # exact retained PID/start/command and original private process group.
        for pid,sig in owned.items():
            if self.signature(pid)==sig:
                current=int(subprocess.check_output(['ps','-p',str(pid),'-o','pgid='],text=True))
                self.assertEqual(current,pid)
                os.killpg(pid,signal.SIGKILL)

    def assert_gone(self, owned):
        remaining={pid:self.signature(pid) for pid,sig in owned.items() if self.signature(pid)==sig}
        self.assertFalse(remaining,'Runtime exited with its admitted Git diagnostics still alive: '+repr(remaining))

    def end_with(self, mode, duplicate=False):
        session=self.ended('printf SHUTDOWN_HISTORY_RETAINED');before=self.fingerprint(session)
        blocked=self.block(self.client.process,session,duplicate)
        try:
            if mode=='shutdown':self.request(self.client.process,'shutdown-check','shutdown')
            elif mode=='eof':self.client.process.stdin.close()
            else:os.kill(self.client.process.pid,mode)
            self.assertEqual(self.client.process.wait(timeout=5),0)
            self.assert_gone(blocked[2])
        finally:self.unblock(blocked)
        self.assertEqual(self.fingerprint(session),before)
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.state(session['id']),session)
        self.assertEqual(self.client.call('session.workspace.inspect',{'id':session['id']})['kind'],'retained')
        self.assertEqual(self.fingerprint(session),before)

    def test_explicit_shutdown_reaps_both_owned_inspection_groups(self):
        self.end_with('shutdown')

    def test_parent_eof_reaps_both_owned_inspection_groups(self):
        self.end_with('eof')

    def test_sigterm_reaps_both_owned_inspection_groups(self):
        self.end_with(signal.SIGTERM)

    def test_sigint_reaps_both_owned_inspection_groups(self):
        self.end_with(signal.SIGINT)

    def test_duplicate_request_ids_do_not_replace_job_ownership(self):
        self.end_with('shutdown',duplicate=True)

    def test_broken_response_pipe_reaps_admitted_diagnostics(self):
        session=self.ended('printf SHUTDOWN_HISTORY_RETAINED');before=self.fingerprint(session)
        self.client.close()
        process=subprocess.Popen([str(runtime.BINARY),'serve','--data-dir',str(self.directory)],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
        blocked=None
        try:
            blocked=self.block(process,session)
            process.stdout.close();self.request(process,'break-response','hello')
            self.assertEqual(process.wait(timeout=5),0)
            self.assert_gone(blocked[2])
        finally:
            if blocked:self.unblock(blocked)
            if process.poll() is None:
                process.stdin.close();process.wait(timeout=5)
            for stream in [process.stdin,process.stdout,process.stderr]:stream.close()
        self.client=runtime.Client(self.directory);self.client.call('hello')
        self.assertEqual(self.fingerprint(session),before)
        self.assertEqual(self.state(session['id']),session)

    def test_timeout_frees_slots_and_input_stop_preserve_other_live_session(self):
        session,_=self.launch('printf "SHUTDOWN_PID=%s\\n" "$$"; while IFS= read -r line; do printf "SHUTDOWN_REPLY=%s\\n" "$line"; done')
        running=self.wait_state(session['id'],{'running'})
        deadline=time.monotonic()+3
        while b'SHUTDOWN_PID=' not in self.output(session['id']) and time.monotonic()<deadline:time.sleep(.02)
        pid=int(self.output(session['id']).split(b'SHUTDOWN_PID=')[1].split()[0]);before=self.signature(pid)
        other,_=self.launch('printf "OTHER_PID=%s\\n" "$$"; while IFS= read -r line; do printf "OTHER_REPLY=%s\\n" "$line"; done')
        other_running=self.wait_state(other['id'],{'running'})
        deadline=time.monotonic()+3
        while b'OTHER_PID=' not in self.output(other['id']) and time.monotonic()<deadline:time.sleep(.02)
        other_pid=int(self.output(other['id']).split(b'OTHER_PID=')[1].split()[0]);other_before=self.signature(other_pid)
        blocked=self.block(self.client.process,running)
        try:
            start=time.monotonic();self.client.call('hello');self.assertLess(time.monotonic()-start,2)
            self.assertIn('Two repository inspections',self.client.call('session.workspace.inspect',{'id':session['id']},error=True))
            self.client.call('session.input',{'id':session['id'],'data':base64.b64encode(b'held-during-diagnostics\n').decode()})
            deadline=time.monotonic()+2
            while b'SHUTDOWN_REPLY=held-during-diagnostics' not in self.output(session['id']) and time.monotonic()<deadline:time.sleep(.02)
            self.assertEqual(self.output(session['id']).count(b'SHUTDOWN_REPLY=held-during-diagnostics'),1)
            self.assertEqual(self.signature(pid),before);self.assertEqual(self.state(other['id']),other_running)
            start=time.monotonic();self.client.call('session.stop',{'id':session['id']});self.assertLess(time.monotonic()-start,2)
            self.wait_state(session['id'],{'stopped'})
            replies=[self.client.messages.get(timeout=12) for _ in range(2)]
            self.assertEqual({r['id'] for r in replies},{'blocked-project','blocked-workspace'})
            self.assertIn('timed out',next(r for r in replies if r['id']=='blocked-project')['error']['message'])
            self.assertEqual(next(r for r in replies if r['id']=='blocked-workspace')['result']['kind'],'unavailable')
            self.assert_gone(blocked[2])
        finally:self.unblock(blocked)
        answer=self.client.call('session.workspace.inspect',{'id':session['id']});self.assertEqual(answer['kind'],'retained')
        self.assertEqual(self.state(other['id']),other_running);self.assertEqual(self.signature(other_pid),other_before)
        self.client.call('session.input',{'id':other['id'],'data':base64.b64encode(b'other-still-live\n').decode()})
        deadline=time.monotonic()+2
        while b'OTHER_REPLY=other-still-live' not in self.output(other['id']) and time.monotonic()<deadline:time.sleep(.02)
        self.assertEqual(self.output(other['id']).count(b'OTHER_REPLY=other-still-live'),1)

    def test_long_lived_children_inherit_only_their_standard_descriptors(self):
        # #240: macOS marks a pipe close-on-exec only after making it, so the indexer could
        # keep a finished Git's output open for ever. A descriptor without the mark stands
        # in for a pipe caught in between.
        reader,low=os.pipe();self.addCleanup(os.close,reader);self.client.close()
        # High enough that no child has a descriptor of its own with this number.
        writer=fcntl.fcntl(low,fcntl.F_DUPFD,240);os.close(low)
        try:self.client=runtime.Client(self.directory,inherit=(writer,))
        finally:os.close(writer)
        self.client.call('hello')
        session,_=self.launch('while IFS= read -r line; do :; done');self.wait_state(session['id'],{'running'})
        def holds(pid):
            if os.path.isdir('/proc/self/fd'):return os.path.lexists(f'/proc/{pid}/fd/{writer}')
            return bool(subprocess.run(['lsof','-nP','-a','-p',str(pid),'-d',str(writer),'-Ff'],capture_output=True).stdout)
        def children():
            rows=[r.split(None,2) for r in subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()]
            return {r[2].rsplit('atlas-runtime ',1)[1].split()[0]:int(r[0]) for r in rows if r[1]==str(self.client.process.pid) and 'atlas-runtime ' in r[2]}
        deadline=time.monotonic()+20
        while not {'index','supervise'}<=set(found:=children()) and time.monotonic()<deadline:time.sleep(.05)
        self.assertLessEqual({'index','supervise'},set(found))
        self.assertTrue(holds(self.client.process.pid))
        self.assertEqual([name for name,pid in found.items() if holds(pid)],[])

    def test_shutdown_reaps_diagnostics_with_a_live_session(self):
        session,_=self.launch('printf "LIVE_SHUTDOWN_PID=%s\\n" "$$"; while IFS= read -r line; do printf "LIVE_REPLY=%s\\n" "$line"; done')
        running=self.wait_state(session['id'],{'running'})
        deadline=time.monotonic()+3
        while b'LIVE_SHUTDOWN_PID=' not in self.output(session['id']) and time.monotonic()<deadline:time.sleep(.02)
        shell=int(self.output(session['id']).split(b'LIVE_SHUTDOWN_PID=')[1].split()[0])
        supervisor=int(subprocess.check_output(['ps','-p',str(shell),'-o','ppid='],text=True))
        proof=self.binding(session);blocked=self.block(self.client.process,running)
        try:
            # Observe the real background status diagnostic as well as both
            # admitted requests. Its owner is the already verified supervisor.
            deadline=time.monotonic()+4;status=[]
            while time.monotonic()<deadline:
                rows=subprocess.check_output(['ps','-axo','pid=,ppid=,command='],text=True).splitlines()
                status=[int(r.split()[0]) for r in rows if len(r.split(None,2))==3 and r.split(None,2)[1]==str(supervisor) and '/usr/bin/git' in r.split(None,2)[2] and str(self.root) in r]
                if status:break
                time.sleep(.01)
            self.assertTrue(status,'Expected a private supervisor status diagnostic')
            owned=blocked[2]|{pid:self.signature(pid) for pid in status+[shell,supervisor]}
            self.request(self.client.process,'shutdown-live','shutdown')
            self.assertEqual(self.client.process.wait(timeout=8),0)
            self.assert_gone(owned)
        finally:self.unblock(blocked)
        self.client.close();self.client=runtime.Client(self.directory);self.client.call('hello')
        stopped=self.state(session['id']);self.assertEqual(stopped['state'],'stopped')
        for key in ('id','workspace','branch','base_commit','created_at'):
            self.assertEqual(stopped[key],running[key])
        self.assertEqual(self.binding(session),proof)
        self.assertIn(b'LIVE_SHUTDOWN_PID=',self.output(session['id']))
        self.assertEqual(self.client.call('session.workspace.inspect',{'id':session['id']})['kind'],'retained')

    @unittest.skipUnless(os.environ.get('ATLAS_PREVIOUS_INSPECTION_RUNTIME'),'actual reviewed B4.A archive required')
    def test_actual_b4_upgrade_downgrade_retains_proof_history_baseline(self):
        current=runtime.BINARY;old=Path(os.environ['ATLAS_PREVIOUS_INSPECTION_RUNTIME'])
        session=self.ended('printf SHUTDOWN_HISTORY_RETAINED');before=self.fingerprint(session);self.client.close()
        try:
            runtime.BINARY=old;self.client=runtime.Client(self.directory);self.client.call('hello')
            self.assertEqual(self.state(session['id']),session);self.assertEqual(self.fingerprint(session),before)
            old_session=self.ended('printf B4_ARCHIVE_HISTORY');old_before=self.fingerprint(old_session)
            self.client.close()
        finally:runtime.BINARY=current
        self.client=runtime.Client(self.directory);self.client.call('hello')
        for value,fingerprint in [(session,before),(old_session,old_before)]:
            self.assertEqual(self.state(value['id']),value)
            # ISO contains the second, intentionally created record in both views;
            # compare the exact immutable Session/output/proof independently.
            self.assertEqual(self.fingerprint(value)[:3],fingerprint[:3])
            self.assertEqual(self.client.call('session.workspace.inspect',{'id':value['id']})['kind'],'retained')
        self.assertEqual(self.git('status','--porcelain'),'')


if __name__=='__main__':unittest.main()
