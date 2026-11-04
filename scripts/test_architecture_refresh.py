#!/usr/bin/env python3
"""SM13.1: the map refreshes after repository changes without a request. A
private runtime with a real Git fixture; debug intervals keep it fast."""
import json
import subprocess
import time
import unittest

import test_runtime as runtime
from test_architecture_worker import DEBUG, client_with


@unittest.skipUnless(DEBUG, 'interval overrides exist only in debug runtimes')
class ArchitectureRefreshTests(unittest.TestCase):
    setUp = runtime.RuntimeTests.setUp
    tearDown = runtime.RuntimeTests.tearDown
    git = runtime.RuntimeTests.git
    launch = runtime.RuntimeTests.launch
    state = runtime.RuntimeTests.state
    wait_state = runtime.RuntimeTests.wait_state

    def restart(self, env):
        self.client.close()
        self.client = client_with(self.directory, env)
        self.client.call('hello')

    def generation(self):
        state = self.client.call('project.architecture.read', {'id': self.project})
        return state.get('full', {}).get('generation', 0), state['job']['state']

    def wait_generation(self, target, timeout=20):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            generation, state = self.generation()
            if generation >= target and state == 'idle':
                return generation
            time.sleep(.05)
        self.fail(f'no generation {target}: {self.generation()}')

    def test_edits_refresh_the_map_and_ignored_output_does_not(self):
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        (self.repo / '.gitignore').write_text('node_modules/\n')
        (self.repo / 'src').mkdir()
        (self.repo / 'src' / 'main.py').write_text('print(1)\n')
        (self.repo / 'node_modules' / 'pkg').mkdir(parents=True)
        (self.repo / 'node_modules' / 'pkg' / 'index.js').write_text('x')
        self.git('add', '-A')
        self.git('commit', '-qm', 'fixture')
        self.client.call('project.architecture.refresh', {'id': self.project})
        first = self.wait_generation(1)
        # The status rides along with activity reads.
        status = self.client.call('activity.read', {'limit': 1})['architecture'][self.project]
        self.assertEqual((status['generation'], status['state']), (first, 'idle'))
        # Output under a directory the last run found ignored never starts a run.
        for i in range(20):
            (self.repo / 'node_modules' / 'pkg' / f'f{i}.js').write_text('x')
        time.sleep(2.5)
        self.assertEqual(self.generation()[0], first)
        # An edit refreshes the map without a request.
        (self.repo / 'src' / 'main.py').write_text('print(2)\n')
        second = self.wait_generation(first + 1)
        # So does a new source directory, untracked.
        (self.repo / 'services').mkdir()
        (self.repo / 'services' / 'api.py').write_text('print(3)\n')
        third = self.wait_generation(second + 1)
        # And a commit (the index and HEAD change).
        self.git('add', '-A')
        self.git('commit', '-qm', 'edit')
        self.wait_generation(third + 1)

    def test_ignored_files_never_start_runs_and_beside_them_source_does(self):
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        (self.repo / '.gitignore').write_text('*.log\n*.swp\n*.sqlite3-journal\n')
        (self.repo / 'services').mkdir()
        (self.repo / 'services' / 'api.py').write_text('print(1)\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'fixture')
        # An editor swap file exists when the map is made.
        (self.repo / 'services' / '.api.py.swp').write_text('swap')
        self.client.call('project.architecture.refresh', {'id': self.project})
        first = self.wait_generation(1)
        # A dev server writing an ignored log and a transient SQLite journal.
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            with open(self.repo / 'app.log', 'a') as log:
                log.write('line\n')
            journal = self.repo / 'db.sqlite3-journal'
            journal.write_text('j')
            journal.unlink()
            time.sleep(.05)
        time.sleep(1)
        self.assertEqual(self.generation()[0], first)
        # Saving the file beside the swap file refreshes.
        (self.repo / 'services' / 'api.py').write_text('print(2)\n')
        self.wait_generation(first + 1)

    def test_writes_inside_a_submodule_never_start_runs(self):
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        sub = self.repo / 'vendor' / 'sub'
        sub.mkdir(parents=True)
        for args in (['init', '-q', '-b', 'main'], ['config', 'user.email', 'a@b.invalid'], ['config', 'user.name', 'A']):
            subprocess.check_call(['/usr/bin/git', '-C', str(sub), *args])
        (sub / 'lib.c').write_text('int x;\n')
        subprocess.check_call(['/usr/bin/git', '-C', str(sub), 'add', 'lib.c'])
        subprocess.check_call(['/usr/bin/git', '-C', str(sub), 'commit', '-qm', 'sub'])
        (self.repo / '.gitignore').write_text('*.log\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'gitlink')
        self.client.call('project.architecture.refresh', {'id': self.project})
        first = self.wait_generation(1)
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            with open(sub / 'server.log', 'a') as log:
                log.write('line\n')
            (sub / 'build.o').write_bytes(b'\0')
            (self.repo / 'app.log').write_text('x')
            time.sleep(.05)
        time.sleep(1)
        self.assertEqual(self.generation()[0], first)
        (self.repo / 'README.md').write_text('outside the submodule\n')
        self.wait_generation(first + 1)

    def test_restart_needs_one_refresh_and_re_add_keeps_numbering(self):
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        first = self.wait_generation(1)
        # After a restart the map is restored but not watched or listed until a
        # client refreshes it once (the app does, per connection).
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        deadline = time.monotonic() + 10
        while 'full' not in self.client.call('project.architecture.read', {'id': self.project}):
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.05)
        self.assertNotIn(self.project, self.client.call('activity.read', {'limit': 1})['architecture'])
        self.client.call('project.architecture.refresh', {'id': self.project})
        second = self.wait_generation(first + 1)
        (self.repo / 'README.md').write_text('edited after restart\n')
        third = self.wait_generation(second + 1)
        # CL4: removal deletes the project's map folder; a re-add (same identity,
        # kept by a stopped session) maps again and continues numbering.
        session, _ = self.launch()
        self.wait_state(session['id'], {'exited', 'stopped', 'failed'})
        # The session's own branch is not this checkout's: no run.
        time.sleep(1.5)
        self.assertEqual(self.generation(), (third, 'idle'))
        self.client.call('project.remove', {'id': self.project})
        self.assertNotIn(self.project, self.client.call('activity.read', {'limit': 1})['architecture'])
        self.assertFalse((self.directory / 'architecture-v1' / self.project).exists())
        self.assertEqual(self.client.call('project.add', {'path': str(self.repo)})['id'], self.project)
        self.assertNotIn('full', self.client.call('project.architecture.read', {'id': self.project}))
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.wait_generation(third + 1)

    def test_startup_deletes_maps_of_removed_projects_and_unread_settings(self):
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.wait_generation(1)
        root = self.directory / 'architecture-v1'
        orphan = root / '0eadea00-5d61-4429-9163-ec505d3b2581' / 'publications'
        orphan.mkdir(parents=True); (orphan / 'old.json').write_text('{}')
        (root / 'repositories').mkdir(); (root / 'repositories' / 'digest.json').write_text('{"read_everything":true}')
        (root / self.project / 'settings.json').write_text('{"read_everything":false}')
        (root / 'notes').mkdir()
        self.restart({})
        self.assertFalse(orphan.parent.exists()); self.assertFalse((root / 'repositories').exists())
        self.assertFalse((root / self.project / 'settings.json').exists())
        self.assertTrue((root / self.project / 'publications').exists()); self.assertTrue((root / 'notes').exists())
        # Restored off the control loop.
        deadline = time.monotonic() + 10
        while 'full' not in self.client.call('project.architecture.read', {'id': self.project}):
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.05)

    def test_a_timed_out_project_is_not_restarted_by_hints(self):
        self.restart({'ATLAS_ARCHITECTURE_WORKER_HOOK': 'hang', 'ATLAS_ARCHITECTURE_DEADLINE_MS': '1500',
                      'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        deadline = time.monotonic() + 15
        while self.client.call('project.architecture.read', {'id': self.project})['job']['state'] != 'failed':
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.05)
        failed = self.client.call('project.architecture.read', {'id': self.project})['job']['generation']
        # Edits keep arriving; the failure pace (60 s from the end of the run)
        # holds them instead of restarting the hung worker every 200 ms.
        for i in range(30):
            (self.repo / 'README.md').write_text(f'edit {i}\n')
            time.sleep(.1)
        job = self.client.call('project.architecture.read', {'id': self.project})['job']
        self.assertEqual((job['generation'], job['state']), (failed, 'failed'))
        record = self.client.call('project.architecture.runs', {'id': self.project})['runs'][0]
        self.assertEqual((record['generation'], record['outcome'], record['reason'], record['tiers']), (failed, 'failed', 'timeout', []))

    def test_runs_that_time_out_are_rerun_with_backoff(self):
        """A repository past the deadline would otherwise be read whole at every
        reconciliation for as long as the project exists."""
        self.restart({'ATLAS_ARCHITECTURE_WORKER_HOOK': 'hang', 'ATLAS_ARCHITECTURE_DEADLINE_MS': '300',
                      'ATLAS_ARCHITECTURE_RECONCILE_MS': '500', 'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        def failures(count, timeout, last):
            ends, deadline = [], time.monotonic()+timeout
            while len(ends) < count and time.monotonic() < deadline:
                job = self.client.call('project.architecture.read', {'id': self.project})['job']
                if job['state'] == 'failed' and job['generation'] != last:
                    last = job['generation']; ends.append(time.monotonic())
                time.sleep(.02)
            self.assertEqual(len(ends), count, 'timed-out runs')
            return [b-a for a, b in zip(ends, ends[1:])], last
        self.client.call('project.architecture.refresh', {'id': self.project})
        # Reruns wait 0.5 s, then 1 s, then 2 s, plus the 0.3 s run each.
        gaps, last = failures(4, 20, None)
        self.assertLess(gaps[0], gaps[1]); self.assertLess(gaps[1], gaps[2])
        self.assertLess(gaps[0], 1.5); self.assertGreater(gaps[2], 2.0)
        # Retry in the app starts at once, and the backoff starts over.
        self.client.call('project.architecture.refresh', {'id': self.project})
        gaps, _ = failures(2, 10, last)
        self.assertLess(gaps[0], 1.5)

    def workers(self):
        rows = subprocess.check_output(['ps', '-axo', 'pid=,ppid=,command='], text=True).splitlines()
        return [row for row in rows if (parts := row.split(None, 2)) and len(parts) == 3
                and parts[1] == str(self.client.process.pid) and parts[2].endswith(' analyze')]

    def job(self, project=None):
        return self.client.call('project.architecture.read', {'id': project or self.project})['job']

    def wait_job(self, predicate, message, timeout=15):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if predicate(job := self.job()):
                return job
            time.sleep(.05)
        self.fail(f'{message}: {self.job()}')

    def test_a_run_reports_progress_and_cancel_keeps_the_previous_map(self):
        # P0.8: a run's phase, files read and elapsed time; Cancel stops it, keeps
        # the map and its files, and holds hints and reconciliation off until the
        # next refresh.
        self.restart({'ATLAS_ARCHITECTURE_CAPTURE_PAUSE_MS': '2500', 'ATLAS_ARCHITECTURE_RECONCILE_MS': '1500',
                      'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        first = self.wait_generation(1)
        self.client.call('project.architecture.refresh', {'id': self.project})
        running = self.wait_job(lambda j: j['state'] == 'running' and j.get('progress', {}).get('phase') == 'reading'
                                and j['progress'].get('total', 0) >= 1, 'a run reading its files')
        self.assertEqual(running['progress']['done'], running['progress']['total'], 'the pause comes after reading')
        later = self.wait_job(lambda j: j.get('elapsed_ms', 0) > running['elapsed_ms'], 'elapsed time moving')
        status = self.client.call('activity.read', {'limit': 1})['architecture'][self.project]
        self.assertEqual((status['state'], status['progress']['phase']), ('running', 'reading'), status)
        self.assertIn('elapsed_ms', status)
        self.assertTrue(self.workers(), 'a worker runs')
        reply = self.client.call('project.architecture.cancel', {'id': self.project})
        self.assertEqual((reply['job']['state'], reply['job'].get('reason')), ('idle', 'cancelled'), reply)
        # P0.9: each run's end is recorded, newest first.
        runs = self.client.call('project.architecture.runs', {'id': self.project})['runs']
        self.assertEqual([(r['generation'], r['outcome']) for r in runs[:2]], [(later['generation'], 'cancelled'), (first, 'complete')])
        self.assertEqual(runs[1]['tiers'], ['structure', 'full'])
        self.assertGreater(runs[1]['duration_ms'], 2000, 'the capture pause')
        self.assertNotIn('progress', reply['job'])
        self.assertFalse(self.workers(), 'the worker is stopped')
        state = self.client.call('project.architecture.read', {'id': self.project})
        self.assertEqual(state['full']['generation'], first, 'the previous map stays')
        folder = self.directory / 'architecture-v1' / self.project / 'publications'
        self.assertFalse([p.name for p in folder.iterdir() if f'{later["generation"]}.' in p.name and 'pending' in p.name],
                         sorted(p.name for p in folder.iterdir()))
        # Neither an edit nor reconciliation starts another run.
        (self.repo / 'README.md').write_text('after cancel\n')
        time.sleep(3)
        job = self.job()
        self.assertEqual((job['state'], job.get('reason')), ('idle', 'cancelled'), job)
        self.assertFalse(self.workers())
        # Cancelling again changes nothing, and neither does the app's own refresh
        # (at launch, after a task ends); the user's refresh maps again.
        self.assertEqual(self.client.call('project.architecture.cancel', {'id': self.project})['job'], job)
        automatic = self.client.call('project.architecture.refresh', {'id': self.project, 'automatic': True})['job']
        self.assertEqual((automatic['state'], automatic.get('reason')), ('idle', 'cancelled'), automatic)
        time.sleep(.5)
        self.assertFalse(self.workers(), 'an automatic refresh started a run')
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.assertGreater(self.wait_generation(first + 1), first)
        self.assertNotIn('reason', self.job())

    def test_a_cancelled_project_removed_and_added_again_maps_from_scratch(self):
        # P0.8 review: removal forgets the cancel, so the app's launch-style
        # automatic refresh maps a re-added project (its ID kept).
        self.restart({'ATLAS_ARCHITECTURE_CAPTURE_PAUSE_MS': '1500', 'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        # A stopped task keeps the project's identity through the removal.
        session, _ = self.launch()
        self.wait_state(session['id'], {'exited', 'stopped', 'failed'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.wait_job(lambda j: j['state'] == 'running', 'a run')
        self.client.call('project.architecture.cancel', {'id': self.project})
        self.client.call('project.remove', {'id': self.project})
        added = self.client.call('project.add', {'path': str(self.repo)})['id']
        self.assertEqual(added, self.project, 'the ID is kept')
        self.client.call('project.architecture.refresh', {'id': self.project, 'automatic': True})
        self.wait_generation(1)
        self.assertIn(self.project, self.client.call('activity.read', {'limit': 1})['architecture'])

    def test_a_first_map_cancelled_during_its_connections_keeps_its_structure(self):
        # P0.8 review: Cancel while a first map's connections are mapped keeps the
        # structure tier it already published (SF1), and no full tier; the app says
        # it shows folders and packages only.
        self.restart({'ATLAS_ARCHITECTURE_WORKER_HOOK': 'slow-full', 'ATLAS_ARCHITECTURE_FULL_DELAY_MS': '8000',
                      'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.wait_job(lambda j: j.get('tier_running') == 'full', 'the run mapping connections')
        job = self.client.call('project.architecture.cancel', {'id': self.project})['job']
        self.assertEqual((job['state'], job.get('reason')), ('idle', 'cancelled'), job)
        state = self.client.call('project.architecture.read', {'id': self.project})
        self.assertEqual(state['structure']['generation'], 1)
        self.assertNotIn('full', state)
        folder = self.directory / 'architecture-v1' / self.project / 'publications'
        self.assertEqual(sorted(p.name for p in folder.iterdir()), ['1.structure.json'])
        self.assertFalse(self.workers())

    def test_a_waiting_project_reports_its_place_and_leaves_the_queue_on_cancel(self):
        self.restart({'ATLAS_ARCHITECTURE_CAPTURE_PAUSE_MS': '2500', 'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        other = self.root / 'other'
        other.mkdir()
        for args in (['init', '-q', '-b', 'main'], ['config', 'user.email', 'a@b'], ['config', 'user.name', 'a']):
            subprocess.check_call(['/usr/bin/git', '-C', str(other), *args])
        (other / 'README.md').write_text('other\n')
        subprocess.check_call(['/usr/bin/git', '-C', str(other), 'add', '-A'])
        subprocess.check_call(['/usr/bin/git', '-C', str(other), 'commit', '-qm', 'other'])
        second = self.client.call('project.add', {'path': str(other)})['id']
        self.client.call('project.architecture.refresh', {'id': self.project})
        self.wait_job(lambda j: j['state'] == 'running', 'the first project running')
        queued = self.client.call('project.architecture.refresh', {'id': second})['job']
        self.assertEqual((queued['state'], queued.get('ahead')), ('queued', 1), queued)
        self.assertEqual(self.client.call('activity.read', {'limit': 1})['architecture'][second].get('ahead'), 1)
        cancelled = self.client.call('project.architecture.cancel', {'id': second})['job']
        self.assertEqual((cancelled['state'], cancelled.get('reason')), ('idle', 'cancelled'), cancelled)
        self.assertNotIn('ahead', cancelled)
        # The first project's run is untouched, and the second never starts.
        self.wait_generation(1)
        time.sleep(1)
        state = self.client.call('project.architecture.read', {'id': second})
        self.assertNotIn('full', state)
        self.assertEqual((state['job']['state'], state['job'].get('reason')), ('idle', 'cancelled'))

    def test_an_unchanged_map_is_kept_at_launch_and_a_change_maps_again(self):
        # P0.13: the app's refresh at launch (automatic) finds the restored map
        # current and runs no analysis; a change made while Noon was closed, the
        # user's own refresh, or another analysis maps again.
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        first = self.wait_generation(1)
        folder = self.directory / 'architecture-v1' / self.project
        files = lambda: sorted(p.name for p in (folder / 'publications').iterdir())
        published = files()
        def launch():
            self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
            deadline = time.monotonic() + 10
            while 'full' not in self.client.call('project.architecture.read', {'id': self.project}):
                self.assertLess(time.monotonic(), deadline)
                time.sleep(.05)
            self.client.call('project.architecture.refresh', {'id': self.project, 'automatic': True})
            deadline = time.monotonic() + 20
            while (job := self.job())['state'] != 'idle':
                self.assertLess(time.monotonic(), deadline, job)
                time.sleep(.05)
            return self.client.call('project.architecture.runs', {'id': self.project})['runs'][0]
        record = launch()
        self.assertEqual(record['outcome'], 'unchanged', record)
        self.assertEqual((self.generation()[0], files()), (first, published), 'no analysis, no new map')
        # Watched again: an edit now maps (a hint).
        (self.repo / 'README.md').write_text('edited after launch\n')
        second = self.wait_generation(first + 1)
        # An edit while Noon is closed.
        self.client.close()
        (self.repo / 'README.md').write_text('edited while closed\n')
        self.client = client_with(self.directory, {'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        self.client.call('hello')
        self.client.call('project.architecture.refresh', {'id': self.project, 'automatic': True})
        third = self.wait_generation(second + 1)
        # The user's refresh always analyzes.
        self.client.call('project.architecture.refresh', {'id': self.project})
        fourth = self.wait_generation(third + 1)
        # A map made under another analysis (an updated Noon) is analyzed again.
        verified = folder / 'verified.json'
        record = json.loads(verified.read_text())
        self.assertEqual(record['generation'], fourth)
        verified.write_text(json.dumps(dict(record, analysis='sha256:' + '0' * 64)))
        self.assertEqual(launch()['outcome'], 'complete')
        fifth = self.generation()[0]
        self.assertGreater(fifth, fourth)
        # The review's case: the repository's own info/attributes marks code as
        # vendored; it decides what the map holds, so a change to it maps again.
        self.assertEqual(launch()['outcome'], 'unchanged')
        (self.repo / '.git' / 'info').mkdir(exist_ok=True)
        (self.repo / '.git' / 'info' / 'attributes').write_text('*.md linguist-vendored\n')
        self.assertEqual(launch()['outcome'], 'complete')
        self.assertGreater(self.generation()[0], fifth)

    def test_a_launch_refresh_before_the_restore_still_checks_the_map(self):
        # The review's race: the app refreshes right after the handshake, before the
        # restore (held back here) delivered the map; the run waits for it and
        # finds the map current instead of analyzing.
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        first = self.wait_generation(1)
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200', 'ATLAS_ARCHITECTURE_RESTORE_DELAY_MS': '1500'})
        self.client.call('project.architecture.refresh', {'id': self.project, 'automatic': True})
        self.assertEqual(self.job()['state'], 'queued', 'held until the restore is in')
        deadline = time.monotonic() + 20
        while (job := self.job())['state'] != 'idle':
            self.assertLess(time.monotonic(), deadline, job)
            time.sleep(.05)
        runs = self.client.call('project.architecture.runs', {'id': self.project})['runs']
        self.assertEqual(runs[0]['outcome'], 'unchanged', runs[:2])
        self.assertEqual(self.generation()[0], first)

    def test_the_users_refresh_analyzes_even_through_a_retry(self):
        # The review's case: a user's refresh meets a passing change and retries;
        # the retry is still the user's, so it analyzes rather than ending unchanged.
        self.restart({'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '60000', 'ATLAS_ARCHITECTURE_CAPTURE_PAUSE_MS': '1500'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        first = self.wait_generation(1, timeout=30)
        self.client.call('project.architecture.refresh', {'id': self.project})
        time.sleep(.5)
        passing = self.repo / 'passing.txt'
        passing.write_text('appears during the capture\n')
        deadline = time.monotonic() + 20
        while self.job().get('reason') != 'repository_changing':
            self.assertLess(time.monotonic(), deadline, self.job())
            time.sleep(.05)
        passing.unlink()
        second = self.wait_generation(first + 1, timeout=30)
        runs = self.client.call('project.architecture.runs', {'id': self.project})['runs']
        self.assertEqual([r['outcome'] for r in runs[:2]], ['complete', 'changing'], runs[:3])
        self.assertGreater(second, first)

    def test_reconciliation_and_removal(self):
        self.restart({'ATLAS_ARCHITECTURE_RECONCILE_MS': '1500', 'ATLAS_ARCHITECTURE_MIN_INTERVAL_MS': '200'})
        self.client.call('project.architecture.refresh', {'id': self.project})
        first = self.wait_generation(1)
        # Without any change a reconciliation run still happens; since P0.13 it
        # finds the map current and publishes nothing new.
        deadline = time.monotonic() + 10
        while not (runs := self.client.call('project.architecture.runs', {'id': self.project})['runs']) \
                or runs[0]['outcome'] != 'unchanged':
            self.assertLess(time.monotonic(), deadline, runs)
            time.sleep(.1)
        self.assertEqual(self.generation()[0], first, 'no new map without a change')
        self.client.call('project.remove', {'id': self.project})
        self.assertNotIn(self.project, self.client.call('activity.read', {'limit': 1})['architecture'])
        (self.repo / 'README.md').write_text('after removal\n')
        time.sleep(2.5)
        self.assertNotIn(self.project, self.client.call('activity.read', {'limit': 1})['architecture'])


if __name__ == '__main__':
    unittest.main()
