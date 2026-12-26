#!/usr/bin/env python3
"""AT3: a relay between scripts/test_task_attachments.swift and a private runtime. It
answers the search for agents itself, with a stand-in for Claude Code, so that the
installed one never runs; records each request in LOG; and does what CONTROL says:

    test_task_attachments_runtime.py RUNTIME DATA CONTROL LOG AGENT

CONTROL is a JSON object: `refuse` (the nth `attachment.put` from now fails, then the
rest too, as a lost upload does, saying `message`), `old` (the capabilities aren't offered)."""
import json
import pathlib
import subprocess
import sys
import threading

runtime, data, control, log, agent = sys.argv[1:6]
child = subprocess.Popen([runtime, 'serve', '--data-dir', data], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
lock, methods = threading.Lock(), {}


def say(line):
    with lock:
        sys.stdout.buffer.write(line)
        sys.stdout.buffer.flush()


def replies():
    for line in child.stdout:
        reply = json.loads(line)
        if methods.pop(reply.get('id'), None) == 'hello' and options().get('old'):
            for name in ('task_attachments_v1', 'later_attachments_v1'):
                reply['result']['capabilities'].remove(name)
            line = json.dumps(reply).encode() + b'\n'
        say(line)


def options():
    return json.loads(pathlib.Path(control).read_text())


threading.Thread(target=replies, daemon=True).start()
providers = [dict(name='Claude Code', program=agent, capabilities=['pty'], structured_attention=True, resume=True)]
puts = 0
for line in sys.stdin.buffer:
    request = json.loads(line)
    method, params = request['method'], request.get('params') or {}
    with open(log, 'a') as f:
        f.write(json.dumps(dict(method=method, file=params.get('file'), task=params.get('task'), offset=params.get('offset'),
                                started=params.get('started'), id=params.get('id'), data=params.get('data') if method.endswith('.input') else None)) + '\n')
    found = dict(git=dict(available=True, version='2.54.0'), providers=providers, login_environment_pending=False)
    if method in ('tools.check', 'providers'):
        say(json.dumps(dict(version=1, id=request['id'], result=found if method == 'tools.check' else providers)).encode() + b'\n')
        continue
    if method == 'attachment.put':
        refuse = options().get('refuse')
        puts = puts + 1 if refuse else 0
        if refuse and puts >= refuse:
            say(json.dumps(dict(version=1, id=request['id'], error=dict(code='operation_failed', message=options().get('message', 'The connection was lost')))).encode() + b'\n')
            continue
    methods[request['id']] = method
    child.stdin.write(line)
    child.stdin.flush()
child.stdin.close()
sys.exit(child.wait())
