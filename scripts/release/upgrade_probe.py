#!/usr/bin/env python3
"""RC2 upgrade probe: data written by an older runtime, opened by the candidate.

For each older runtime: add a disposable project, run a task to its exit, stop the
runtime; then open the same data folder with the candidate runtime and check that
the project, the task (ID, base commit, branch, workspace, state, exit code), the
workspace file and the terminal output are kept, then start a new task there.
Usage: upgrade_probe.py <candidate runtime> <old runtime>..."""
import base64
import json
import queue
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from pathlib import Path


class Client:
    def __init__(self, binary, directory):
        self.process = subprocess.Popen([str(binary), 'serve', '--data-dir', str(directory)],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.messages = queue.Queue()
        threading.Thread(target=self.receive, daemon=True).start()
        self.counter = 0

    def receive(self):
        for line in self.process.stdout:
            self.messages.put(json.loads(line))
        self.messages.put(None)

    def call(self, method, params=None):
        self.counter += 1
        self.process.stdin.write(json.dumps(dict(version=1, id=str(self.counter), method=method, params=params or {})).encode() + b'\n')
        self.process.stdin.flush()
        while True:
            response = self.messages.get(timeout=20)
            if response is None:
                raise AssertionError('runtime disconnected: ' + self.process.stderr.read().decode()[-2000:])
            if response.get('id') == str(self.counter):
                break
        if 'error' in response:
            raise AssertionError(f'{method}: {response["error"]}')
        return response['result']

    def close(self):
        try:
            self.call('shutdown')
        finally:
            self.process.stdin.close()
            self.process.wait(timeout=10)

    def session(self, identity):
        return next(s for s in self.call('snapshot')['sessions'] if s['id'] == identity)

    def wait(self, identity, states):
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            session = self.session(identity)
            if session['state'] in states:
                return session
            time.sleep(.05)
        raise AssertionError(f'timed out waiting for {states}: {session}')

    def output(self, identity):
        chunks, after = [], 0
        while True:
            page = self.call('session.output', {'id': identity, 'after': after})
            if not page['chunks']:
                return b''.join(chunks)
            for chunk in page['chunks']:
                chunks.append(base64.b64decode(chunk['data']))
                after = chunk['seq']


def git(repo, *args):
    return subprocess.check_output(['/usr/bin/git', '-C', str(repo), *args], text=True).strip()


def start(client, project, marker):
    identity = str(uuid.uuid4())
    client.call('session.start', dict(id=identity, project_id=project, title='Upgrade probe', provider='Shell',
                                      program='/bin/sh', args=['-c', f"printf '{marker}\\n' > probe.txt; printf '{marker}\\n'; exit 3"]))
    return identity


def probe(candidate, old):
    with tempfile.TemporaryDirectory(prefix='atlas-upgrade-') as temp:
        root = Path(temp).resolve()
        repo = root / 'upgrade project'
        repo.mkdir()
        git(repo, 'init', '-q', '-b', 'main')
        (repo / 'README.md').write_text('fixture\n')
        git(repo, 'add', 'README.md')
        git(repo, '-c', 'user.email=probe@example.invalid', '-c', 'user.name=Probe', 'commit', '-qm', 'fixture')
        state = root / 'state'
        client = Client(old, state)
        client.call('hello')
        project = client.call('project.add', {'path': str(repo)})['id']
        identity = start(client, project, 'OLD-MARKER')
        before = client.wait(identity, {'exited'})
        old_output = client.output(identity)
        client.close()
        assert b'OLD-MARKER' in old_output, old_output

        client = Client(candidate, state)
        try:
            client.call('hello')
            snapshot = client.call('snapshot')
            assert project in [p['id'] for p in snapshot['projects']], snapshot['projects']
            after = client.session(identity)
            kept = ['id', 'project_id', 'branch', 'workspace', 'state', 'exit_code', 'base_commit', 'created_at']
            changed = {k: (before.get(k), after.get(k)) for k in kept if before.get(k) != after.get(k)}
            assert not changed, changed
            assert (Path(after['workspace']) / 'probe.txt').read_text() == 'OLD-MARKER\n'
            assert client.output(identity) == old_output, 'terminal output changed'
            fresh = start(client, project, 'NEW-MARKER')
            ended = client.wait(fresh, {'exited'})
            assert ended.get('exit_code') == 3, ended
            assert b'NEW-MARKER' in client.output(fresh)
        finally:
            client.close()
        return sorted(k for k in kept if k in before)


def main():
    candidate, olds = sys.argv[1], sys.argv[2:]
    failed = False
    for old in olds:
        try:
            fields = probe(candidate, old)
            print(f'PASS {Path(old).name}: kept {", ".join(fields)}, workspace file, output; new task ran')
        except Exception as error:
            failed = True
            print(f'FAIL {Path(old).name}: {error}')
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
