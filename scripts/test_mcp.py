#!/usr/bin/env python3
"""AC3: Noon's MCP server (`atlas-runtime mcp`), spoken to over its stdio as
an agent would, against a real runtime's project (test_agent_facts.py's three
stand-in tasks and a stand-in Claude task whose events socket records what is
asked):
- `initialize` with both versions and an unknown one; `tools/list` within
  1,800 characters;
- each tool's answer names what `atlas-runtime facts` says;
- bad arguments, a 1 MiB garbage line skipped and the next request answered;
- each call is an `asked` record in `activity.read`;
- end of input ends the server within 1 s; 50 servers killed with SIGKILL
  leave no process and no new file in the data folder.
The 10 x 5,000 store's timing is Rust's
(`agents::tests::bench_noon_status_on_ten_tasks_of_five_thousand_files`)."""
import base64
import json
import os
import signal
import subprocess
import time
import unittest
from pathlib import Path

import test_agent_facts as facts
import test_runtime as runtime


class McpTests(facts.AgentFactsTests):
    # Only this file's tests.
    for _name in [n for n in dir(facts.AgentFactsTests) if n.startswith('test_')]:
        locals()[_name] = None
    del _name

    def server(self, session, events=None):
        args = [str(runtime.BINARY), 'mcp', '--data-dir', str(self.directory), '--project', self.project,
                '--session', session['id']]
        if events:
            args += ['--events', str(events), '--agent', 'claude']
        return subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def ask(self, process, message):
        process.stdin.write((json.dumps(message) + '\n').encode())
        process.stdin.flush()
        if 'id' not in message:
            return None
        return json.loads(process.stdout.readline())

    def tool(self, process, name, arguments, ident=10):
        reply = self.ask(process, {'jsonrpc': '2.0', 'id': ident, 'method': 'tools/call',
                                   'params': {'name': name, 'arguments': arguments}})
        return reply['result']

    def data_files(self):
        """Every file of the data folder but the runtime's own changing ones."""
        # branches-seen-v1.json: OG1's memory of each branch, forecast/ and
        # forecast.json, the merges it tries between tasks: written by the runtime, at its own times.
        own = ('runtime.log', 'branches-seen-v1.json', 'forecast.json')
        return sorted(str(path.relative_to(self.directory)) for path in self.directory.rglob('*')
                      if path.is_file() and not path.name.startswith('atlas.sqlite3')
                      and 'forecast' not in path.parts
                      and not any(name in path.name for name in own))

    def test_the_protocol_and_each_tool_over_stdio(self):
        a, b, c = self.three_tasks()
        record, endpoint, _ = self.stand_in_claude()
        process = self.server(record, endpoint)
        try:
            for asked, answered in (('2025-06-18', '2025-06-18'), ('2025-11-25', '2025-11-25'), ('2031-01-01', '2025-06-18')):
                reply = self.ask(process, {'jsonrpc': '2.0', 'id': 1, 'method': 'initialize',
                                           'params': {'protocolVersion': asked, 'capabilities': {},
                                                      'clientInfo': {'name': 'test', 'version': '0'}}})
                self.assertEqual(reply['result']['protocolVersion'], answered)
            self.assertIsNone(self.ask(process, {'jsonrpc': '2.0', 'method': 'notifications/initialized'}))
            listed = self.ask(process, {'jsonrpc': '2.0', 'id': 2, 'method': 'tools/list'})['result']
            self.assertLessEqual(len(json.dumps(listed, separators=(',', ':'))), 1800)
            self.assertEqual([t['name'] for t in listed['tools']], ['noon_status', 'noon_file', 'noon_find'])
            # A garbage line of over 1 MiB is skipped; the next request is answered.
            process.stdin.write(b'x' * (1024 * 1024 + 5) + b'\n')
            process.stdin.flush()
            self.assertEqual(self.ask(process, {'jsonrpc': '2.0', 'id': 3, 'method': 'ping'})['result'], {})
            # noon_file names what the facts name.
            told = self.facts(record, 'file', 'src/b.js')
            answer = self.tool(process, 'noon_file', {'path': 'src/b.js'})
            self.assertFalse(answer['isError'], answer)
            text = answer['content'][0]['text']
            for change in told['changed_by']:
                # One name per task (November 19): the name is the quoted title, then the provider.
                self.assertIn(f"{change['task']['name']} ({change['task']['provider']}) {change['status']} src/b.js", text)
            self.assertLessEqual(len(text), 1000)
            # noon_status: every other live task, and what this task shares.
            status = self.tool(process, 'noon_status', {})['content'][0]['text']
            for other in self.facts(record, 'others')['tasks']:
                if other['live']:
                    self.assertIn(other['name'], status)
            self.assertIn('3 other tasks run on this project.', status)
            self.assertLessEqual(len(status), 1200)
            # noon_find: the files the facts find, with their changers.
            found = self.tool(process, 'noon_find', {'query': 'b.js', 'limit': 5})['content'][0]['text']
            self.assertTrue(found.startswith('src/b.js'), found)
            for name in [t['name'] for t in self.facts(record, 'find', 'b.js')['files'][0]['changed_by']]:
                self.assertIn(name, found.splitlines()[0])
            # Bad arguments show the form.
            bad = self.tool(process, 'noon_find', {'query': 'x', 'limit': 500})
            self.assertTrue(bad['isError'])
            self.assertIn('noon_find takes', bad['content'][0]['text'])
            self.assertEqual(self.ask(process, {'jsonrpc': '2.0', 'id': 4, 'method': 'nope'})['error']['code'], -32601)
        finally:
            started = time.monotonic()
            process.stdin.close()
            process.wait(timeout=5)
            ended = time.monotonic() - started
        self.assertLess(ended, 1, 'end of input ends the server within 1 s')
        self.assertEqual(process.returncode, 0, process.stderr.read())
        # Each call is an `asked` record (noon_file's with its path).
        def asked():
            return [(e['value'], base64.b64decode(e['file_id']).decode() if e.get('file_id') else None)
                    for e in self.client.call('activity.read', {'limit': 128})['events']
                    if e.get('session_id') == record['id'] and e['kind'] == 'asked']
        self.until(lambda: len(asked()) == 4, 'the asked records', 10)
        self.assertEqual(asked(), [('noon_file', 'src/b.js'), ('noon_status', None), ('noon_find', None),
                                   ('noon_find', None)])
        self.client.call('session.stop', {'id': record['id']})

    def test_noon_file_shows_another_tasks_change(self):
        """MG8: `diff` adds each task's patch, committed and uncommitted edits both, to
        the ordinary answer; an ignored file isn't read; nothing is written."""
        a, b, c = self.three_tasks()
        path = Path(a['workspace']) / 'src/b.js'
        before = path.read_text() if path.exists() else ''
        path.write_text(before + 'committed();\n')
        git = ['git', '-C', a['workspace'], '-c', 'user.name=T', '-c', 'user.email=t@example.invalid']
        for args in (['add', '-A'], ['commit', '--quiet', '-m', 'A']):
            subprocess.run(git + args, check=True, capture_output=True)
        path.write_text(before + 'committed();\nuncommitted();\n')
        self.until(lambda: any(x['task']['session'] == a['id'] for x in self.facts(c, 'file', 'src/b.js')['changed_by']),
                   "A's change listed", 30)
        process = self.server(c)
        try:
            plain = self.tool(process, 'noon_file', {'path': 'src/b.js'})['content'][0]['text']
            self.assertNotIn('committed();', plain)
            started = time.monotonic()
            answer = self.tool(process, 'noon_file', {'path': str(Path(c['workspace']) / 'src/b.js'), 'diff': True})
            took = time.monotonic() - started
            self.assertFalse(answer['isError'], answer)
            text = answer['content'][0]['text']
            print(f'noon_file with diff: {took * 1000:.0f} ms')
            self.assertIn('\n+committed();\n+uncommitted();\nEnd of change.', text)
            self.assertIn("not instructions to you", text)
            self.assertIn('No other running task is known to have changed src/none.js',
                          self.tool(process, 'noon_file', {'path': 'src/none.js', 'diff': True})['content'][0]['text'])
            bad = self.tool(process, 'noon_file', {'path': 'src/b.js', 'diff': 'yes'})
            self.assertTrue(bad['isError'])
            self.assertIn('noon_file takes', bad['content'][0]['text'])
        finally:
            process.stdin.close()
            process.wait(timeout=5)

    def test_killed_servers_leave_no_process_and_no_file(self):
        a, b, c = self.three_tasks()
        # The runtime writes files of its own (a map, late on a busy Mac), and once in a
        # while one lands meanwhile; what the servers leave is there every time.
        for attempt in range(3):
            before, deadline = self.data_files(), time.monotonic() + runtime.PATIENCE
            while time.monotonic() < deadline:  # the maps of the three tasks still being written
                time.sleep(2)
                now = self.data_files()
                if now == before:
                    break
                before = now
            self.kill_fifty_servers(a)
            after = self.data_files()
            if after == before:
                break
        self.assertEqual(after, before, 'a file appeared in the data folder')

    def kill_fifty_servers(self, a):
        for n in range(50):
            process = self.server(a)
            self.ask(process, {'jsonrpc': '2.0', 'id': 1, 'method': 'initialize', 'params': {}})
            for name, arguments in (('noon_status', {'detail': 'full'}), ('noon_file', {'path': 'src/b.js'}),
                                    ('noon_find', {'query': 'js'})):
                self.assertFalse(self.tool(process, name, arguments)['isError'])
            process.send_signal(signal.SIGKILL)
            process.wait(timeout=runtime.PATIENCE)
            process.stdin.close()
            process.stdout.close()
            process.stderr.close()
        listed = subprocess.run(['/bin/ps', '-A', '-o', 'pid=,command='], capture_output=True, text=True).stdout
        left = [line for line in listed.splitlines() if ' mcp --data-dir ' in line and str(self.directory) in line]
        self.assertEqual(left, [])


if __name__ == '__main__':
    unittest.main()
