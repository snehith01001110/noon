#!/usr/bin/env python3
"""Graph protocol fixtures in disposable repositories and separate runtime data."""
import base64
import errno
import json
import os
from pathlib import Path
import time
import unittest
import test_runtime


class GraphTests(unittest.TestCase):
    setUp = test_runtime.RuntimeTests.setUp
    tearDown = test_runtime.RuntimeTests.tearDown
    git = test_runtime.RuntimeTests.git

    def graph(self, project=None):
        return self.client.call('project.graph', {'id': project or self.project})

    def page(self, graph, area, **extra):
        return self.client.call('project.graph.files', dict(id=graph['project_id'], revision=graph['revision'], area_id=area, **extra))

    def test_inventory_compatibility_revision_content_membership_and_read_only_scan(self):
        file = self.repo/'src/client/app.txt'; file.parent.mkdir(parents=True); file.write_text('one')
        (self.repo/'.gitignore').write_text('ignored/\n')
        (self.repo/'ignored').mkdir(); (self.repo/'ignored/noise').write_text('ignored')
        index = self.repo/'.git/index'; before_index = index.read_bytes()
        before_status = self.git('status', '--porcelain')
        first = self.graph(); time.sleep(.01); second = self.graph()
        self.assertEqual(first['schema_version'], 1)
        self.assertEqual(first['coverage'], 'inventory_only')
        self.assertEqual(first['edges'], [])
        self.assertEqual(first['revision'], second['revision'])
        self.assertNotEqual(first['observed_at'], second['observed_at'])
        self.assertEqual(first['head_commit'], self.git('rev-parse', 'HEAD'))
        self.assertEqual(first['file_count'], self.client.call('project.map', {'id': self.project})['file_count'])
        self.assertEqual(before_index, index.read_bytes())
        self.assertEqual(before_status, self.git('status', '--porcelain'))
        os.utime(file, ns=(1234567890000000000, 1234567890000000000))
        self.assertEqual(first['revision'], self.graph()['revision'])
        file.write_text('two')  # Same size, different bytes.
        changed = self.graph(); self.assertNotEqual(first['revision'], changed['revision'])
        self.assertEqual([a['id'] for a in first['areas']], [a['id'] for a in changed['areas']])
        file.unlink(); self.assertNotEqual(changed['revision'], self.graph()['revision'])
        (self.repo/'ignored/noise').write_text('different ignored data')
        stable = self.graph(); self.assertEqual(stable['revision'], self.graph()['revision'])

    def test_pagination_defaults_stale_revision_and_cursor_binding(self):
        directory = self.repo/'src/client'; directory.mkdir(parents=True)
        for n in range(205): (directory/f'{n:03}.js').write_text(str(n))
        graph = self.graph(); area = next(a['id'] for a in graph['areas'] if a['name'] == 'src/client')
        first = self.page(graph, area); self.assertEqual(len(first['files']), 200)
        last = self.page(graph, area, cursor=first['next_cursor']); self.assertEqual(len(last['files']), 5)
        self.assertIsNone(last['next_cursor']); self.assertEqual(last['total_count'], 205)
        self.assertEqual(len({f['id'] for f in first['files'] + last['files']}), 205)
        root_area = next(a['id'] for a in graph['areas'] if a['name'] == 'Project files')
        params = dict(id=self.project, revision=graph['revision'], area_id=root_area, cursor=first['next_cursor'])
        self.assertIn('cursor belongs', self.client.call('project.graph.files', params, error=True))
        for invalid in (0, 201):
            self.assertIn('between', self.client.call('project.graph.files', dict(id=self.project, revision=graph['revision'], area_id=area, limit=invalid), error=True))
        self.assertIn('invalid value', self.client.call('project.graph.files', dict(id=self.project, revision=graph['revision'], area_id=area, limit=-1), error=True))
        params['area_id'] = area; params['cursor'] = 'invalid'
        self.assertIn('Invalid graph cursor', self.client.call('project.graph.files', params, error=True))
        (directory/'000.js').write_text('changed')
        params['cursor'] = first['next_cursor']
        self.assertIn('Stale graph revision', self.client.call('project.graph.files', params, error=True))
        current = self.graph()
        params['revision'] = current['revision']
        self.assertIn('cursor belongs', self.client.call('project.graph.files', params, error=True))
        self.assertIn('dependency evidence is unavailable', self.client.call('project.graph.evidence', dict(id=self.project, revision=current['revision'], edge_id='made-up'), error=True))

    def test_projects_with_identical_paths_have_distinct_area_and_file_identities(self):
        other = self.root/'other'; other.mkdir()
        for args in [('init','-q','-b','main'), ('config','user.email','graph@example.invalid'), ('config','user.name','Graph')]:
            test_runtime.subprocess.check_call(['/usr/bin/git','-C',str(other),*args])
        (other/'README.md').write_text('fixture\n')
        test_runtime.subprocess.check_call(['/usr/bin/git','-C',str(other),'add','.'])
        test_runtime.subprocess.check_call(['/usr/bin/git','-C',str(other),'commit','-qm','fixture'])
        other_id = self.client.call('project.add', {'path':str(other)})['id']
        a = self.graph(); b = self.graph(other_id)
        self.assertNotEqual(a['areas'][0]['id'], b['areas'][0]['id'])
        pa = self.page(a, a['areas'][0]['id']); pb = self.page(b, b['areas'][0]['id'])
        self.assertEqual(pa['files'][0]['path'], pb['files'][0]['path'])
        self.assertNotEqual(pa['files'][0]['id'], pb['files'][0]['id'])
        self.assertIn('cursor belongs', self.client.call('project.graph.files', dict(id=other_id, revision=b['revision'], area_id=b['areas'][0]['id'], cursor=base64.urlsafe_b64encode(json.dumps(dict(schema_version=1,project_id=self.project,revision=a['revision'],kind='files',owner_id=a['areas'][0]['id'],offset=0)).encode()).decode().rstrip('=')), error=True))

    def test_unusual_names_and_symlink_targets_are_preserved_without_target_reads(self):
        names = ['space\tline\n.js', ':(glob)*', '-leading.js', '日本語.js']
        for name in names: (self.repo/name).write_text('fixture')
        raw = b'bad-\xff.js'
        try: fd = os.open(os.fsencode(self.repo)+b'/'+raw, os.O_CREAT|os.O_WRONLY, 0o600)
        except OSError as error:
            if error.errno != errno.EILSEQ: raise
        else:
            os.write(fd, b'raw'); os.close(fd); names.append(os.fsdecode(raw))
        outside = self.root/'outside'; outside.write_text('secret-one')
        link = self.repo/'link'; link.symlink_to(outside)
        first = self.graph(); files = self.page(first, first['areas'][0]['id'])['files']
        for file in files:
            token = file['id'].split(':', 2)[2]
            decoded = base64.urlsafe_b64decode(token + '=' * (-len(token) % 4))
            self.assertTrue((os.fsencode(self.repo)+b'/'+decoded) in [os.fsencode(self.repo)+b'/'+os.fsencode(name) for name in names + ['README.md','link']])
        self.assertEqual(next(f for f in files if f['path'] == 'link')['kind'], 'symlink')
        outside.write_text('secret-two')
        self.assertEqual(first['revision'], self.graph()['revision'])
        link.unlink(); link.symlink_to(self.root/'missing')
        self.assertNotEqual(first['revision'], self.graph()['revision'])

    def test_pages_adapt_to_byte_limit_without_losing_files(self):
        directory = self.repo/'src/client'
        for n in range(4): directory /= str(n) + 'x'*150
        directory.mkdir(parents=True)
        for n in range(200): (directory/(f'{n:03}'+'y'*120+'.js')).write_text('x')
        graph = self.graph(); area = next(a['id'] for a in graph['areas'] if a['name'] == 'src/client')
        first = self.page(graph, area); self.assertLess(len(first['files']), 200)
        files = first['files']; cursor = first['next_cursor']
        while cursor:
            page = self.page(graph, area, cursor=cursor)
            self.assertLessEqual(len(json.dumps(page, separators=(',',':')).encode()), 256*1024)
            files += page['files']; cursor = page['next_cursor']
        self.assertEqual(len(files), 200); self.assertEqual(len({f['id'] for f in files}), 200)

    def test_limits_return_visible_errors_and_keep_bridge_usable(self):
        large = self.repo/'large.bin'
        with large.open('wb') as file: file.truncate(17*1024*1024)
        self.assertIn('Graph limit reached', self.client.call('project.graph', {'id':self.project}, error=True))
        self.assertEqual(self.client.call('hello')['protocol_version'], 1)
        large.unlink()
        for n in range(5):
            with (self.repo/f'budget-{n}.bin').open('wb') as file: file.truncate(13*1024*1024)
        self.assertIn('64 MiB', self.client.call('project.graph', {'id':self.project}, error=True))
        self.assertEqual(self.client.call('hello')['protocol_version'], 1)
        for n in range(5): (self.repo/f'budget-{n}.bin').unlink()
        for n in range(4001):
            directory = self.repo/f'area-{n:04}'; directory.mkdir(); (directory/'file').write_text('')
        self.assertIn('4,000 areas', self.client.call('project.graph', {'id':self.project}, error=True))
        self.assertEqual(self.client.call('hello')['protocol_version'], 1)

    def test_overview_byte_budget_returns_error_without_closing_bridge(self):
        for n in range(1800):
            directory = self.repo/(f'{n:04}-'+'x'*235)
            directory.mkdir(); (directory/'file').write_text('')
        self.assertIn('response byte budget exceeded', self.client.call('project.graph', {'id':self.project}, error=True))
        self.assertEqual(self.client.call('hello')['protocol_version'], 1)

    def test_gitlinks_keep_membership_without_reading_submodule_contents(self):
        head = self.git('rev-parse', 'HEAD')
        self.git('update-index', '--add', '--cacheinfo', f'160000,{head},vendor')
        directory = self.repo/'vendor'; directory.mkdir()
        content = directory/'private'; content.write_text('one')
        first = self.graph()
        files = self.page(first, first['areas'][0]['id'])['files']
        self.assertEqual(next(f for f in files if f['path'] == 'vendor')['kind'], 'submodule')
        self.assertEqual(first['file_count'], 2)
        self.assertTrue(any(d['code'] == 'submodule_contents_unavailable' and d['count'] == 1 for d in first['diagnostics']))
        content.write_text('two')
        self.assertEqual(first['revision'], self.graph()['revision'])
        self.git('update-index', '--force-remove', 'vendor')
        self.assertNotEqual(first['revision'], self.graph()['revision'])

    def test_graph_identity_change_is_refused(self):
        original = self.repo/'.git'; original.rename(self.repo/'.original-git')
        other = self.root/'replacement'; other.mkdir()
        test_runtime.subprocess.check_call(['/usr/bin/git','-C',str(other),'init','-q'])
        (self.repo/'.git').write_text('gitdir: '+str(other/'.git')+'\n')
        self.assertIn('identity changed', self.client.call('project.graph', {'id':self.project}, error=True))

    def test_graph_inspection_limit_and_control_loop_responsiveness(self):
        fifo = self.root/'blocked-config'; os.mkfifo(fifo)
        config = self.repo/'.git/config'; original = config.read_text()
        config.write_text(original+'\n[include]\n\tpath = '+str(fifo)+'\n')
        try:
            identities = []
            for method in ['project.graph','project.graph','project.graph','hello']:
                self.client.counter += 1; identity = str(self.client.counter); identities.append(identity)
                self.client.process.stdin.write(json.dumps(dict(version=1,id=identity,method=method,params={} if method=='hello' else {'id':self.project})).encode()+b'\n')
            start = time.monotonic(); self.client.process.stdin.flush()
            fast = [self.client.messages.get(timeout=2), self.client.messages.get(timeout=2)]
            self.assertLess(time.monotonic()-start, 2)
            responses = {r['id']:r for r in fast}
            self.assertIn('Two repository inspections', responses[identities[2]]['error']['message'])
            self.assertEqual(responses[identities[3]]['result']['protocol_version'], 1)
            for _ in range(2): self.assertIn('timed out', self.client.messages.get(timeout=8)['error']['message'])
        finally: config.write_text(original)


if __name__ == '__main__': unittest.main(verbosity=2)
