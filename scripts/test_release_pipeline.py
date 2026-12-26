#!/usr/bin/env python3
"""scripts/release/pipeline.py and wait_for_mac.py without GitHub, a build or a
release: what they read and write, whose approval counts, and the order of the stages
through a failure and a resume."""
import contextlib
import io
import json
import os
import plistlib
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / 'scripts'), str(ROOT / 'scripts/release')]
import cargo_test_again
import check_dependencies
import iphone
import iphone_build
import pipeline
import ready
import swift_test_again
import tested_before
import wait_for_mac
from pipeline import Stop

OLD, NEW = 'a' * 64, 'b' * 64
PAGE = f'''"softwareVersion": "0.6.0",
<p>Version 0.6.0 · macOS 27 or later</p>
<summary>SHA-256 · version 0.6.0</summary>
<code>{OLD}</code>
<p>A post about 0.6.0</p>'''


def review(state, login=pipeline.OWNER, name='release'):
    return {'state': state, 'user': {'login': login}, 'environments': [{'name': name}]}


class GitHub:
    """The Release run as its page behaves: the Mac's jobs read the newest status, a
    group that failed ends the run, and the approval opens the last group. Time passes
    only when the command waits."""

    def __init__(self, tests='success', approves=True, app=pipeline.Release):
        self.tests, self.approves, self.before, self.after = tests, approves, app.before, app.after
        self.statuses, self.jobs, self.reviews = {}, {}, []
        self.waited, self.reruns, self.unsent, self.log = 0, 0, set(), []
        self.jobs = {name: None for name in ['tests', *self.before]}
        self.tick()

    def tick(self):
        for job, conclusion in list(self.jobs.items()):
            if conclusion is None:
                self.jobs[job] = self.tests if job == 'tests' else {
                    'success': 'success', 'failure': 'failure'}.get(self.statuses.get(job))
        if self.first('success') and self.reviews and self.after[0] not in self.jobs:
            self.jobs.update({name: None for name in self.after})
            self.tick()

    def first(self, conclusion):
        return all(self.jobs[name] == conclusion for name in ['tests', *self.before])

    def run(self):
        if None in self.jobs.values():
            status = 'in_progress'
        elif self.first('success') and self.after[0] not in self.jobs:
            status = 'waiting'
        else:
            status = 'completed'
        good = set(self.jobs.values()) == {'success'}
        return {'id': 7, 'status': status, 'conclusion': ('success' if good else 'failure') if status == 'completed' else None}

    def sleep(self, seconds):
        self.waited += seconds
        if self.waited > 3600:
            raise AssertionError('the command waits for ever')
        if self.run()['status'] == 'waiting' and self.approves:
            self.reviews.append(review('approved'))
        self.tick()

    def api(self, path, *arguments):
        if '/statuses/' in path:
            state, stage = arguments[1].split('=')[1], arguments[3].rsplit('/', 1)[1]
            if (stage, state) in self.unsent:
                self.unsent.discard((stage, state))
                raise Stop('no network')
            self.statuses[stage] = state
            self.log.append((stage, state))
            return {}
        if path.endswith('/approvals'):
            return self.reviews
        if '/jobs' in path:
            return {'jobs': [{'conclusion': c} for c in self.jobs.values()]}
        raise AssertionError(path)

    def rerun(self):
        assert self.run()['status'] == 'completed'
        self.reruns += 1
        self.tests = 'success'
        self.jobs = {name: c if c == 'success' else None for name, c in self.jobs.items()}


class Pretend(pipeline.Release):
    """A release on that GitHub whose stages only say they ran."""
    checks = (lambda: None,)

    def __init__(self, folder, github, fail=(), rehearsal=False):
        self.main, self.rc, self.out, self.github = Path(folder), 900, Path(folder), github
        self.file = self.out / 'pipeline.json'
        self.state = json.loads(self.file.read_text()) if self.file.exists() else {
            'rc': 900, 'version': '9.9.9', 'build': 1, 'commit': 'c' * 40, 'run': 7, 'rehearsal': rehearsal,
            'source': folder, 'done': {}, 'final': NEW}
        self.fail, self.ran, self.head = set(fail), [], 'c' * 40
        for stage in self.before + self.after:
            setattr(self, stage, lambda stage=stage: self.stage(stage))

    def stage(self, name):
        self.ran.append(name)
        if name in self.fail:
            raise Stop(f'{name} broke')
        return 'fine'

    def workflow(self):
        return self.github.run()

    def output(self, *command, cwd=None):
        if command[:3] == ('gh', 'run', 'rerun'):
            self.github.rerun()
            return ''
        return {'rev-parse': self.head, 'status': ''}[command[1]]


def tests_run(number=5, sha='c' * 40, **changed):
    """A run of the release's tests as GitHub lists it."""
    return {'id': number, 'path': '.github/workflows/runtime.yml', 'status': 'completed', 'conclusion': 'success',
            'head_sha': sha, 'head_repository': {'full_name': pipeline.REPO}, 'html_url': f'https://runs/{number}',
            'created_at': datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'), **changed}


class PipelineTests(unittest.TestCase):
    def test_the_notes_are_the_version_s_own_section(self):
        guide = '# Guide\n\n## 1.2.0 release notes\n\nNew.\n\n- a\n\n## 1.1.0 release notes\n\nOld.\n'
        self.assertEqual(pipeline.notes_for(guide, '1.2.0'), 'New.\n\n- a\n')
        self.assertEqual(pipeline.notes_for(guide, '1.1.0'), 'Old.\n')
        for missing in ('1.3.0', '1.2', '1x2.0'):
            with self.assertRaises(Stop):
                pipeline.notes_for(guide, missing)

    def test_the_repository_s_own_notes_and_versions_read(self):
        versions = pipeline.project_versions((ROOT / 'atlas.xcodeproj/project.pbxproj').read_text())
        self.assertEqual(len(versions), 1, versions)
        version, build = next(iter(versions))
        self.assertTrue(build.isdigit())
        pipeline.notes_for((ROOT / 'docs/RELEASE_USER_GUIDE.md').read_text(), version)

    def test_the_site_and_cask_change_only_their_version_and_checksum(self):
        page = pipeline.site_page(PAGE, '0.6.1', NEW)
        self.assertEqual(page, PAGE.replace(OLD, NEW).replace('0.6.0', '0.6.1').replace('about 0.6.1', 'about 0.6.0'))
        self.assertEqual(pipeline.site_page(page, '0.6.1', NEW), page, 'again changes nothing')
        self.assertEqual(pipeline.cask(f'version "0.6.0"\nsha256 "{OLD}"', '0.6.1', NEW), f'version "0.6.1"\nsha256 "{NEW}"')
        with self.assertRaises(Stop):
            pipeline.site_page(PAGE + f'<code>{OLD}</code>', '0.6.1', NEW)

    def test_only_the_owner_s_approval_of_the_release_counts(self):
        self.assertTrue(pipeline.approved([review('approved')]))
        for reviews in ([], [review('approved', 'someone')], [review('approved', name='other')], [review('pending')]):
            self.assertFalse(pipeline.approved(reviews), reviews)
        for reviews in ([review('rejected'), review('approved')], [review('approved'), review('rejected')]):
            with self.assertRaises(Stop):
                pipeline.approved(reviews)

    def test_only_the_owner_s_newest_status_counts(self):
        def status(state, login='owner', context='release/7/soak'):
            return {'context': context, 'state': state, 'creator': {'login': login}}
        self.assertIsNone(wait_for_mac.latest([status('success', 'someone'), status('success', context='release/6/soak')],
                                              'release/7/soak', 'owner'))
        statuses = [status('success', 'someone'), status('pending'), status('failure')]
        self.assertEqual(wait_for_mac.latest(statuses, 'release/7/soak', 'owner')['state'], 'pending')

    def play(self, release, resume=False):
        """Runs the release on its GitHub, silently; the Stop it ended with, or None."""
        github = release.github
        with mock.patch.multiple(pipeline, api=github.api, output=release.output), \
                mock.patch.object(pipeline.time, 'sleep', github.sleep), contextlib.redirect_stdout(io.StringIO()), \
                contextlib.redirect_stderr(io.StringIO()):
            try:
                release.resume() if resume else release.go()
            except Stop as why:
                return str(why)

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = folder.name

    def ended(self, github):
        """How the page ended, its jobs having read the last reports."""
        github.sleep(20)
        return github.run()['conclusion']

    def gates(self):
        path = Path(self.folder) / 'gates.txt'
        return path.read_text() if path.exists() else ''

    def test_the_stages_run_in_order_with_the_approval_between(self):
        github = GitHub()
        release = Pretend(self.folder, github)
        self.assertIsNone(self.play(release))
        self.assertEqual(release.ran, pipeline.BEFORE + pipeline.AFTER)
        self.assertEqual((self.ended(github), github.reruns), ('success', 0))
        self.assertIn('PUBLISHED', self.gates())

    def test_every_stage_can_fail_and_resume_from_there(self):
        for stage in pipeline.BEFORE + pipeline.AFTER:
            with self.subTest(stage), tempfile.TemporaryDirectory() as self.folder:
                github, every = GitHub(), pipeline.BEFORE + pipeline.AFTER
                release = Pretend(self.folder, github, fail=[stage])
                self.assertEqual(self.play(release), f'{stage} broke')
                self.assertEqual(release.ran, every[:every.index(stage) + 1])
                self.assertEqual(self.gates(), '')
                github.sleep(20)
                self.assertEqual(github.run()['status'], 'completed', 'the later jobs ended too')
                again = Pretend(self.folder, github)
                self.assertIsNone(self.play(again, resume=True))
                self.assertEqual(again.ran, every[every.index(stage):])
                self.assertEqual((self.ended(github), github.reruns), ('success', 1))
                self.assertEqual(len(github.reviews), 1, 'approved once')

    def test_a_resume_at_once_before_the_page_saw_the_failure(self):
        for stage in pipeline.BEFORE + pipeline.AFTER:
            with self.subTest(stage), tempfile.TemporaryDirectory() as self.folder:
                github = GitHub()
                self.play(Pretend(self.folder, github, fail=[stage]))
                self.assertIsNone(self.play(Pretend(self.folder, github), resume=True))
                self.assertEqual(self.ended(github), 'success')

    def test_a_resume_while_it_waits_for_the_approval_sees_it(self):
        github = GitHub()
        release = Pretend(self.folder, github)
        release.wait_for_approval = lambda: (_ for _ in ()).throw(Stop('the session closed'))
        self.assertEqual(self.play(release), 'the session closed')
        github.waited = 0
        self.assertIsNone(self.play(Pretend(self.folder, github), resume=True))
        self.assertLess(github.waited, 200)

    def test_a_report_that_never_arrived_is_sent_again(self):
        for lost in (('regression', 'success'), ('notarize', 'success')):
            with self.subTest(lost), tempfile.TemporaryDirectory() as self.folder:
                github = GitHub()
                github.unsent = {lost}
                self.assertEqual(self.play(Pretend(self.folder, github)), 'no network')
                again = Pretend(self.folder, github)
                self.assertIsNone(self.play(again, resume=True))
                self.assertNotIn(lost[0], again.ran)
                self.assertEqual(self.ended(github), 'success')

    def test_a_failed_test_on_github_stops_before_the_approval(self):
        github = GitHub(tests='failure')
        release = Pretend(self.folder, github)
        self.assertIn('ended (failure) before an approval', self.play(release))
        self.assertEqual(release.ran, pipeline.BEFORE)
        again = Pretend(self.folder, github)
        self.assertIsNone(self.play(again, resume=True))
        self.assertEqual((again.ran, github.reruns), (pipeline.AFTER, 1))

    def test_nothing_is_published_without_the_owner_s_approval(self):
        for reviews, why in (([], 'waits for ever'), ([review('approved', 'someone')], 'waits for ever'), ([review('rejected')], 'rejected')):
            with self.subTest(why), tempfile.TemporaryDirectory() as self.folder:
                github = GitHub(approves=False)
                github.reviews = reviews
                release = Pretend(self.folder, github)
                try:
                    said = self.play(release)
                except AssertionError as error:
                    said = str(error)
                self.assertIn(why, said)
                self.assertEqual(release.ran, pipeline.BEFORE)

    def test_a_rejection_after_the_approval_still_ends_it(self):
        github = GitHub()
        self.play(Pretend(self.folder, github, fail=['notarize']))
        github.reviews.append(review('rejected'))
        again = Pretend(self.folder, github)
        self.assertIn('rejected', self.play(again, resume=True))
        self.assertEqual(again.ran, [])

    def test_publishing_through_a_draft_whatever_was_there(self):
        """The real publish with a stand-in GitHub: no release, a draft an interruption
        left, one this release published, and one it didn't."""
        class Releases:
            def __init__(self, there, breaks=False):
                self.there, self.breaks, self.calls = there, breaks, []

            def view(self, command, **_):
                draft = {'draft': 'true', 'published': 'false'}.get(self.there)
                lost = self.there == 'unanswered'
                return mock.Mock(returncode=0 if draft else 1, stdout=draft or '',
                                 stderr='error connecting' if lost else 'release not found')

            def output(self, *command, cwd=None):
                self.calls.append(command[2] if command[0] == 'gh' else command[0])
                if command[:3] == ('gh', 'release', 'create'):
                    assert '--draft' in command
                    self.there = 'draft'
                if command[:3] == ('gh', 'release', 'upload') and self.breaks:
                    raise Stop('the upload broke')
                if command[:3] == ('gh', 'release', 'edit'):
                    self.there = 'published'
                if command[0] == 'curl':
                    name = command[3].rsplit('/', 1)[1]
                    Path(command[3]).write_bytes((final / name).read_bytes() if self.there == 'published' else b'old')
                return 'key'

        folder = Path(self.folder)
        final = folder / 'final'
        final.mkdir()
        (final / 'Noon.zip').write_bytes(b'zip')
        (folder / 'release-notes.md').write_text('New.\n')
        signed = []

        def sign(log, *command):
            signed.append(command)
            (final / 'appcast.xml').write_text(f'edSignature="{len(signed)}"')

        def publish(releases, **state):
            release = Pretend(self.folder, GitHub())
            release.state.update(final=pipeline.sha256(final / 'Noon.zip'), **state)
            release.run_script = sign
            with mock.patch.multiple(pipeline, api=release.github.api, output=releases.output), \
                    mock.patch.object(pipeline.subprocess, 'run', releases.view), \
                    mock.patch.object(pipeline.time, 'sleep', lambda _: None), contextlib.redirect_stdout(io.StringIO()):
                try:
                    return pipeline.Release.publish(release), release
                except Stop as why:
                    return str(why), release

        broken = Releases(None, breaks=True)
        self.assertEqual(publish(broken)[0], 'the upload broke')
        self.assertEqual((broken.there, broken.calls), ('draft', ['create', 'upload']))
        # The same release again (its state was saved): the draft is finished, not signed twice.
        left = Releases('draft')
        said, release = publish(left)
        self.assertIn('is the latest', said)
        self.assertEqual(left.calls[:2], ['upload', 'edit'])
        self.assertEqual(len(signed), 1)
        # Published before an interruption: only the download is checked.
        ours = Releases('published')
        self.assertIn('is the latest', publish(ours)[0])
        self.assertEqual(ours.calls, ['curl', 'curl', '/usr/libexec/PlistBuddy', 'xcrun'])
        (folder / 'pipeline.json').unlink()
        self.assertIn('by something else', publish(Releases('published'))[0])
        self.assertIn('did not say', publish(Releases('unanswered'))[0])
        self.assertEqual(len(signed), 1)

    def test_only_this_release_s_run_and_asking_again(self):
        release = Pretend(self.folder, GitHub())
        run = {'head_sha': 'c' * 40, 'path': '.github/workflows/release.yml', 'status': 'waiting'}
        for changed, good in (({}, True), ({'head_sha': 'd' * 40}, False), ({'path': '.github/workflows/runtime.yml'}, False)):
            with mock.patch.object(pipeline, 'api', lambda path: {**run, **changed}):
                if good:
                    self.assertEqual(pipeline.Release.workflow(release)['status'], 'waiting')
                else:
                    self.assertRaises(Stop, pipeline.Release.workflow, release)
        for error, times in (('HTTP 502', 8), ('error connecting to api.github.com', 8), ('HTTP 429', 8), ('HTTP 404', 1), ('HTTP 403', 1)):
            asked = []

            def broken(*command):
                asked.append(command)
                raise Stop(error)
            with mock.patch.object(pipeline, 'output', broken), mock.patch.object(pipeline.time, 'sleep', lambda _: None), \
                    contextlib.redirect_stdout(io.StringIO()):
                self.assertRaises(Stop, pipeline.api, 'x')
            self.assertEqual(len(asked), times, error)

    def test_only_failures_with_a_test_s_name_run_again(self):
        one = 'test a::b ... FAILED\ntest result: FAILED. 3 passed; 1 failed; 0 ignored\n'
        self.assertEqual(cargo_test_again.failed(one + 'error: 1 target failed:\n'), ['a::b'])
        for name, text in (('a crash beside it', one + 'process didn\'t exit successfully (signal: 6, SIGABRT)\nerror: 2 targets failed:\n'),
                           ('an exit beside it', one + 'error: 2 targets failed:\n'),
                           ('a doctest', one + 'test src/lib.rs - a (line 1) ... FAILED\ntest result: FAILED. 0 passed; 1 failed; 0 ignored\nerror: 2 targets failed:\n'),
                           ('a build', 'error: could not compile\n')):
            self.assertIsNone(cargo_test_again.failed(text), name)

    def test_only_named_swift_failures_run_again(self):
        def executed(failures):
            how = 'failed' if failures else 'passed'
            return (f"Test Suite 'All tests' {how} at 2026-12-22 09:00:00.000.\n"
                    f'\t Executed 9 tests, with 2 tests skipped and {failures} failures (0 unexpected) in 1 (1) seconds\n')

        def ran(issues):
            return f'✘ Test run with 7 tests in 1 suites failed after 9 seconds with {issues} issues.\n'
        case = ("/a/PushTests.swift:3: error: -[CoreTests.PushTests testOne] : XCTAssertTrue failed\n"
                "Test Case '-[CoreTests.PushTests testOne]' failed (1.2 seconds).\n")
        two = '✘ Test two() failed after 82.9 seconds with 1 issue.\n'
        old, fine, new = case + executed(1), executed(0), two + ran(1)
        good = '✔ Test run with 7 tests in 1 suites passed after 9 seconds.\n'
        failed, passed = swift_test_again.failed, swift_test_again.passed
        self.assertEqual(failed(old + good), [r'^CoreTests\.PushTests/testOne$'])
        self.assertEqual(failed(fine + new), [r'[./]two\('])
        self.assertEqual(failed(fine + '✘ Test two(n:) with 3 test cases failed after 1 seconds with 2 issues.\n' + ran(2)), [r'[./]two\('])
        self.assertEqual(len(failed(old + new)), 2)
        for name, text in (('a build', 'error: fatalError\n'), ('a crash', old + 'error: Exited with unexpected signal code 5\n'),
                           ('the second half never ran', old), ('the first half never ended', case + good),
                           ('a title', fine + two + '✘ Test "A title" failed after 1 seconds with 1 issue.\n' + ran(2)),
                           ('an issue of no test', fine + two + ran(2)), ('a garbled line', case + executed(2) + good),
                           ('a second one garbled', case.replace('testOne]\'', 'testOther]\'') + executed(1) + good),
                           ('one without a name', old + ran(1))):
            self.assertIsNone(failed(text), name)
        self.assertTrue(passed(0, '\t Executed 1 test, with 0 failures (0 unexpected) in 1 (1) seconds\n'))
        self.assertTrue(passed(0, good))
        self.assertFalse(passed(0, '\t Executed 1 test, with 1 test skipped and 0 failures\n'))
        self.assertFalse(passed(0, '\t Executed 0 tests, with 0 failures\n✔ Test run with 0 tests passed after 0.001 seconds.\n'))
        self.assertFalse(passed(1, good))

    def test_a_source_that_moved_builds_and_publishes_nothing(self):
        release = Pretend(self.folder, GitHub())
        release.head = 'd' * 40
        self.assertIn('not the frozen commit', self.play(release))
        self.assertEqual(release.ran, [])

    def test_a_rehearsal_does_nothing_and_can_fail_once(self):
        github = GitHub()
        release = Pretend(self.folder, github, rehearsal=True)
        release.state['fail'] = 'notarize'
        self.assertIn('on purpose', self.play(release))
        again = Pretend(self.folder, github)
        self.assertIsNone(self.play(again, resume=True))
        self.assertEqual(release.ran + again.ran, [])
        self.assertIn('REHEARSAL', self.gates())
        self.assertNotIn('PUBLISHED', self.gates())

    def test_a_failure_only_written_down_in_a_report_counts(self):
        good = {'candidate-driver.log': 'notices check exit 0\nrelease build exit 0\n',
                'inspect.txt': 'exit 0\nSUPublicEDKey matches the source (32 bytes)\n== help\nidentical\n',
                'package.txt': 'contents identical\nmodes and links identical (155 entries)\nexit 0\n',
                'upgrade-probe.log': 'PASS rc1\nupgrade probe exit 0\n',
                'embedded.txt': 'LayoutHelperClientTests (embedded helper) exit 0\n'}
        self.assertEqual(pipeline.candidate_problems(good), [])
        for name, old, new in (('inspect.txt', 'exit 0', 'exit 1'), ('inspect.txt', 'matches the source', 'MISMATCH'),
                               ('inspect.txt', '\nidentical', ''), ('package.txt', 'contents identical', 'Only in extract'),
                               ('upgrade-probe.log', 'PASS', 'FAIL'), ('embedded.txt', 'exit 0', 'exit 1'),
                               ('candidate-driver.log', 'notices check exit 0', 'notices check exit 1')):
            self.assertTrue(pipeline.candidate_problems({**good, name: good[name].replace(old, new, 1)}), (name, new))

    def test_an_iphone_build_is_a_new_one(self):
        self.assertEqual(iphone.next_build({('0.1.0', '2')}, [1]), ('0.1.0', 2))
        self.assertRaises(Stop, iphone.next_build, {('0.1.0', '1')}, [1])
        self.assertRaises(Stop, iphone.next_build, {('0.1.0', '2'), ('0.1.0', '3')}, [1])
        named = pipeline.project_versions((ROOT / iphone.PROJECT / 'project.pbxproj').read_text())
        self.assertEqual(len(named), 1, 'the project reads')
        runs = [{'display_title': title, 'conclusion': conclusion} for title, conclusion in (
            ('Release iPhone 0.1.0 (2)', 'success'), ('Rehearsal iPhone 0.1.0 (3)', 'success'),
            ('Release iPhone 0.1.0 (4)', 'failure'), ('Release iPhone 0.1.0 (5)', None))]
        self.assertEqual(iphone.builds(runs, 'success'), [2])
        self.assertEqual(iphone.builds(runs, 'under way'), [5])

    def test_starting_an_iphone_release(self):
        """What GitHub is asked to run, and what stops it before that."""
        secrets = [*iphone_build.SECRETS, *(part[3] for part in iphone_build.PARTS)]
        version, build = next(iter(pipeline.project_versions((ROOT / iphone.PROJECT / 'project.pbxproj').read_text())))

        def start(there=secrets, head='c' * 40, runs=(), rehearsal=False, advisory_error=None):
            sent, release = [], iphone.IPhoneRelease.__new__(iphone.IPhoneRelease)
            release.main, release.state = ROOT, None
            release.latest_main, release.tested = lambda: 'c' * 40, lambda commit: 5

            def api(path):
                if '/secrets' in path:
                    return {'secrets': [{'name': name} for name in there]}
                return {'workflow_runs': runs} if path.endswith('runs?per_page=100') else {'head_sha': head}

            def output(*command, cwd=None):
                sent.append(command)
                return (ROOT / iphone.PROJECT / 'project.pbxproj').read_text() if command[0] == 'git' else 'https://github.com/x/actions/runs/7'
            with mock.patch.object(iphone, 'api', api), mock.patch.object(iphone, 'output', output), \
                    mock.patch.object(pipeline, 'output', output), \
                    mock.patch.object(pipeline, 'check_dependencies', side_effect=advisory_error), \
                    contextlib.redirect_stdout(io.StringIO()):
                try:
                    release.start(rehearsal)
                except Stop as why:
                    return str(why), sent
            return None, sent
        why, sent = start()
        self.assertIsNone(why)
        for wanted in ('iphone.yml', f'version={version}', f'build={build}', 'rehearsal=false', 'tested=5'):
            self.assertIn(wanted, sent[-1])
        self.assertIn('rehearsal=true', start(rehearsal=True, advisory_error=Stop('advisory'))[1][-1])
        why, sent = start(advisory_error=Stop('advisory'))
        self.assertEqual(why, 'advisory')
        self.assertEqual([command[0] for command in sent], ['git'])
        for changed, said in (({'there': secrets[1:]}, secrets[0]),
                              ({'runs': [{'display_title': f'Release iPhone {version} ({build})', 'conclusion': 'success'}]}, 'uploaded already'),
                              ({'runs': [{'display_title': f'Release iPhone {version} ({build})', 'conclusion': None}]}, 'under way')):
            why, sent = start(**changed)
            self.assertIn(said, why)
            self.assertEqual([command[0] for command in sent], ['git'], 'nothing was started')
        why, sent = start(head='d' * 40)
        self.assertIn('moved', why)
        self.assertEqual(sent[-1][:3], ('gh', 'run', 'cancel'))

    def test_what_the_iphone_app_is_signed_as(self):
        build = iphone_build
        info = {'CFBundleIdentifier': build.BUNDLE, 'CFBundleShortVersionString': '0.1.0', 'CFBundleVersion': '2'}
        self.assertEqual(build.app_problems(info, '0.1.0', 2), [])
        self.assertEqual(len(build.app_problems(info, '0.1.0', 3)), 1)
        self.assertIn(f'"{build.GROUP}"', (ROOT / 'noon-phone/NoonPhoneKit/Sources/NoonPhonePush/PhonePushKey.swift').read_text())
        now, expires = datetime(2026, 12, 24), datetime(2027, 12, 24)
        for _, bundle, name, _ in build.PARTS:
            rights = build.rights_for(name, bundle)
            self.assertNotIn('$(', str(rights))
            shipped = {**rights, **({'aps-environment': 'production'} if 'aps-environment' in rights else {})}
            self.assertEqual(build.signed_problems(shipped, name, bundle), [])
            self.assertEqual(len(build.signed_problems({**shipped, 'get-task-allow': True}, name, bundle)), 1)
            for lost in rights:
                self.assertTrue(build.signed_problems({k: v for k, v in shipped.items() if k != lost}, name, bundle), lost)
            profile = {'Entitlements': shipped, 'ExpirationDate': expires, 'DeveloperCertificates': [b'ours']}
            self.assertEqual(build.profile_problems(profile, bundle, b'ours', now), [])
            for changed in ({'ExpirationDate': now}, {'DeveloperCertificates': [b'other']}, {'ProvisionedDevices': ['x']},
                            {'IsXcodeManaged': True}, {'Entitlements': {**shipped, 'application-identifier': 'T.other'}},
                            {'Entitlements': {**shipped, 'com.apple.security.application-groups': []}}):
                self.assertEqual(len(build.profile_problems({**profile, **changed}, bundle, b'ours', now)), 1, changed)
        self.assertIn('aps-environment', build.rights_for('NoonPhone', build.BUNDLE))
        self.assertTrue(build.signed_problems(build.rights_for('NoonPhone', build.BUNDLE), 'NoonPhone', build.BUNDLE),
                        'notifications for development are not for the store')

    def test_what_the_app_store_would_refuse_in_the_iphone_app(self):
        build = iphone_build
        info = {'UIDeviceFamily': [1], 'ITSAppUsesNonExemptEncryption': False}
        self.assertEqual(build.store_problems(info), [])
        self.assertEqual(build.store_problems({'UIDeviceFamily': [1]}, f'{build.BUNDLE}.card'), [])
        for changed in ({'UIDeviceFamily': [1, 2]}, {'UIDeviceFamily': None}, {'ITSAppUsesNonExemptEncryption': True},
                        {'ITSAppUsesNonExemptEncryption': None}):
            self.assertEqual(len(build.store_problems({**info, **changed})), 1, changed)
        self.assertIs(plistlib.loads((ROOT / 'noon-phone/NoonPhone-Info.plist').read_bytes())['ITSAppUsesNonExemptEncryption'], False)

        ours = plistlib.loads((ROOT / 'noon-phone/NoonPhone/PrivacyInfo.xcprivacy').read_bytes())
        calls = build.called('_stat\n_fstat\n_OBJC_CLASS_$_NSUserDefaults\n_nw_path_get_status\n',
                             'Contents of (__TEXT,__objc_methname) section\n0x0000000100 init\n')
        self.assertEqual(build.call_problems('Noon', b'', calls, ours), [])
        self.assertEqual(len(build.call_problems('Noon', b'', calls, {})), 2, 'files and settings')
        unexplained = {'NSPrivacyAccessedAPITypes': [{**entry, 'NSPrivacyAccessedAPITypeReasons': []}
                                                     for entry in ours['NSPrivacyAccessedAPITypes']]}
        self.assertEqual(len(build.call_problems('Noon', b'', calls, unexplained)), 2)
        for private in (b'sendmsg_x', b'recvmsg_x'):
            self.assertIn(private.decode(), build.call_problems('Noon', b'\0' + private + b'\0', set(), ours)[0])
        for symbols, methods in (('_mach_absolute_time', ''), ('_statfs', ''), ('_NSURLVolumeTotalCapacityKey', ''),
                                 ('', '0x01 systemUptime'), ('', '0x01 activeInputModes')):
            self.assertEqual(len(build.call_problems('Noon', b'', build.called(symbols, methods), ours)), 1, symbols + methods)
        self.assertEqual(build.call_problems('Noon', b'', {'getattrlist'}, ours), [], 'a reason for file times covers it')
        storage = build.called('_$s7SwiftUI10AppStorageV12wrappedValuexvg\n', '')
        self.assertEqual(len(build.call_problems('Noon', b'', storage, {})), 1, '@AppStorage alone')

    def test_every_program_in_the_iphone_app_is_looked_at(self):
        build, app = iphone_build, Path(self.folder) / 'Noon.app'
        program = b'\xcf\xfa\xed\xfe'
        for folder, bundle, _, _ in build.PARTS:
            (app / folder).mkdir(parents=True, exist_ok=True)
            (app / folder / 'Info.plist').write_bytes(plistlib.dumps(
                {'UIDeviceFamily': [1], 'ITSAppUsesNonExemptEncryption': False}))
            (app / folder / 'Program').write_bytes(program)
        (app / 'PrivacyInfo.xcprivacy').write_bytes((ROOT / 'noon-phone/NoonPhone/PrivacyInfo.xcprivacy').read_bytes())

        def look(uses):
            def run(*command, **options):
                part = Path(command[-1]).parent.name
                return f'_{uses[part]}\n' if command[1] == 'nm' and part in uses else ''
            with mock.patch.object(build, 'run', run):
                return build.inspect(app)
        self.assertEqual(look({'Noon.app': 'stat'}), [])
        problems = look({'NoonCard.appex': 'stat'})
        self.assertEqual(len(problems), 1, 'the app\'s reasons don\'t cover an extension')
        self.assertIn('NoonCard.appex', problems[0])
        (app / 'PlugIns/NoonAlerts.appex/Program').write_bytes(b'not a program')
        self.assertIn('only 2 programs', look({})[0])

    def test_the_upload_sends_only_what_was_approved(self):
        build, keys = iphone_build, {'APPLE_API_KEY': 'key', 'APPLE_API_KEY_ID': 'ID', 'APPLE_API_ISSUER': 'issuer'}

        def send(*replies, rehearsal=False):
            sent, left = [], list(replies)

            def altool(command, **options):
                sent.append(command[2])
                code, text = left.pop(0)
                return subprocess.CompletedProcess(command, code, text)
            with mock.patch.object(build.subprocess, 'run', altool), mock.patch.dict(os.environ), \
                    contextlib.redirect_stdout(io.StringIO()):
                os.environ.pop('GITHUB_STEP_SUMMARY', None)
                try:
                    build.send('Noon.ipa', '0.1.0', '2', keys, Path(self.folder), rehearsal)
                except build.Stop as why:
                    return sent, str(why)
            return sent, None
        good = (0, 'VERIFY SUCCEEDED with no errors')
        self.assertEqual(send(good, good), (['--validate-app', '--upload-package'], None))
        self.assertEqual(send(good, rehearsal=True), (['--validate-app'], None))
        self.assertEqual(send(good, (0, 'ERROR DELETING RESUME FILE\nUPLOAD SUCCEEDED with no errors'))[1], None)
        self.assertEqual(send(good, (0, 'Upload succeeded.'))[1], None)
        for bad in ((1, 'x'), (0, '*** Error: x'), (0, ''), (1, good[1])):
            self.assertIn('succeeded', send(bad)[1])
        self.assertIn('TestFlight', send(good, (1, 'The bundle version must be higher than the previously uploaded version.'))[1])
        with mock.patch.object(build, 'OUT', Path(self.folder)), mock.patch.object(build, 'sign') as sign:
            (build.OUT / 'Noon.xcarchive.tar').write_bytes(b'another')
            self.assertRaisesRegex(build.Stop, 'approved', build.upload, '0.1.0', '2', 'a' * 64, False)
            with mock.patch.dict(os.environ, {name: '' for name in build.SECRETS}):
                self.assertRaisesRegex(build.Stop, 'lacks IPHONE_CERTIFICATE', build.upload, '0.1.0', '2',
                                       build.sha256(build.OUT / 'Noon.xcarchive.tar'), False)
            sign.assert_not_called()

    def test_only_the_approved_job_names_the_iphone_s_keys(self):
        workflow = (ROOT / '.github/workflows/iphone.yml').read_text()
        jobs, approved = workflow.split('\n  upload:\n')
        self.assertNotIn('secrets.', jobs)
        self.assertNotIn('environment:', jobs)
        self.assertIn('\n    needs: [tests, build]\n', approved)
        self.assertIn('\n    environment: release\n', approved)
        self.assertNotIn('*tools', approved, 'nothing is built beside the keys')
        for name in [*iphone_build.SECRETS, *(part[3] for part in iphone_build.PARTS)]:
            self.assertIn(f'{name}: ${{{{ secrets.{name} }}}}', approved)

    def test_only_a_recent_pass_on_the_same_files_counts_for_a_release(self):
        now = datetime(2026, 12, 23, 12, tzinfo=timezone.utc)
        run = tests_run(created_at='2026-12-20T12:00:00Z')

        def refusal(tree='t', jobs=(), **changed):
            return tested_before.refusal({**run, **changed}, 't', tree, pipeline.REPO, lambda: jobs, now)
        self.assertIsNone(refusal())
        # A Release counts for the tests it ran itself, never for those it took from another.
        release = {'path': '.github/workflows/release.yml@main'}
        own, taken = {'name': 'Tests / Linux', 'conclusion': 'success'}, {'name': 'Tests, passed earlier on the same files', 'conclusion': 'success'}
        self.assertIsNone(refusal(jobs=[own], **release))
        for jobs in ([], [taken], [taken, {'name': 'Tests', 'conclusion': 'skipped'}], [{**own, 'conclusion': 'failure'}]):
            self.assertTrue(refusal(jobs=jobs, **release), jobs)
        for changed in ({'tree': 'other'}, {'tree': None}, {'path': '.github/workflows/fast.yml'}, {'path': '.github/workflows/iphone.yml'},
                        {'conclusion': 'failure'}, {'conclusion': None, 'status': 'in_progress'}, {'conclusion': 'cancelled'},
                        {'head_repository': {'full_name': 'someone/noon'}}, {'head_repository': None},
                        {'created_at': '2026-12-16T11:00:00Z'}):
            self.assertTrue(refusal(**changed), changed)
        self.assertTrue(tested_before.refusal(run, None, None, pipeline.REPO, list, now), 'two unknown trees are not the same')

    def test_the_run_found_has_the_candidate_s_own_files(self):
        """The commit may differ (a branch tested before it landed); the tree may not."""
        trees = {'c' * 40: 'same', 'b' * 40: 'same', 'd' * 40: 'other'}

        def output(*command, cwd=None):
            tree = trees.get(command[-1].split('^')[0])
            if not tree:
                raise Stop('unknown commit')
            return tree
        release = Pretend(self.folder, GitHub())
        for runs, found in (([], None), ([tests_run(1, 'd' * 40), tests_run(2, 'e' * 40)], None),
                            ([tests_run(1, 'd' * 40), tests_run(3, 'b' * 40), tests_run(4)], 3)):
            with mock.patch.multiple(pipeline, api=lambda path: {'workflow_runs': runs}, output=output), \
                    contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(release.tested('c' * 40), found)

    def test_the_page_is_told_which_run_tested_it(self):
        for app, tested in ((Pretend, None), (Pretend, 5)):
            asked = []

            def output(*command, cwd=None):
                asked.append(command)
                return 'https://github.com/x/actions/runs/7'
            with tempfile.TemporaryDirectory() as folder:
                release = app(folder, GitHub())
                release.state['tested'] = tested
                with mock.patch.object(pipeline, 'output', output), \
                        mock.patch.object(release, 'check_source'), \
                        mock.patch.object(pipeline, 'check_dependencies') as check:
                    release.begin_workflow()
                check.assert_called_once_with('c' * 40, mac_source=folder)
            self.assertEqual('tested=5' in asked[0], bool(tested), asked)
            self.assertIn('rehearsal=false', asked[0])

    def test_resume_with_no_run_checks_dependencies_before_dispatch(self):
        release = Pretend(self.folder, GitHub())
        release.state['run'] = None
        with mock.patch.object(pipeline, 'dispatch') as dispatch, \
                mock.patch.object(pipeline, 'check_dependencies', side_effect=Stop('advisory')) as check, \
                mock.patch.object(release, 'check_source', side_effect=Stop('changed source')) as source:
            with self.assertRaisesRegex(Stop, 'changed source'):
                release.resume()
            check.assert_not_called()
            source.side_effect = None
            with self.assertRaisesRegex(Stop, 'advisory'):
                release.resume()
        dispatch.assert_not_called()

    def test_mac_preflight_checks_the_release_build_environment(self):
        overrides = {'ATLAS_RUST_TOOLCHAIN': 'terminal-only', 'RUSTUP_TOOLCHAIN': 'pinned', 'RUSTC': '/usr/bin/false',
                     'CARGO_BUILD_RUSTC': '/usr/bin/false'}
        with mock.patch.dict(os.environ, overrides), \
                mock.patch.object(ready, 'said', return_value=(1, 'missing Rust target')) as said:
            with self.assertRaisesRegex(Stop, 'missing Rust target'):
                pipeline.check_dependencies('c' * 40, mac_source=self.folder)
        self.assertEqual(said.call_args.args[-2:], ('--mac-release-source', self.folder))
        self.assertEqual(said.call_args.kwargs['env']['RUSTUP_TOOLCHAIN'], 'pinned')
        self.assertNotIn('ATLAS_RUST_TOOLCHAIN', said.call_args.kwargs['env'])
        self.assertEqual(said.call_args.kwargs['env']['RUSTC'], 'rustc')

    def test_release_requires_standard_libraries_for_linux_and_ios(self):
        source = Path(self.folder).resolve()
        tools = {'rustc': '1.94.1', 'zig': '0.17.1', 'cargo-zigbuild': '0.24.1'}
        targets = ('x86_64-unknown-linux-musl', 'aarch64-unknown-linux-musl',
                   'aarch64-apple-ios', 'aarch64-apple-ios-sim')

        def rustup_proxy(command, *, cwd, text, timeout):
            self.assertEqual(cwd, source)
            self.assertEqual(command[4], str(source / 'scripts/remote/tool-path.sh'))
            executable, *arguments = command[5:]
            if arguments[:2] == ['--print', 'target-libdir']:
                self.assertEqual(executable, 'rustc')
                return str(source / arguments[-1]) + '\n'
            return tools[executable]

        with mock.patch.dict(os.environ, {'ATLAS_RUST_TOOLCHAIN': ''}), \
                mock.patch.object(check_dependencies.subprocess, 'check_output', side_effect=rustup_proxy):
            for target in targets:
                (source / target).mkdir()
            for target in targets[1::2]:
                (source / target / 'libstd-fixture.rlib').touch()
            self.assertEqual(list(check_dependencies.tool_problems(tools, source)), [
                f'The release needs Rust target {target}: run rustup target add --toolchain 1.94.1 {target}'
                for target in targets[::2]
            ])
            for target in targets[::2]:
                (source / target / 'libstd-fixture.rlib').touch()
            self.assertEqual(list(check_dependencies.tool_problems(tools, source)), [])

    def test_the_iphone_s_skipped_tests_are_in_the_mac_app_s(self):
        workflow = (ROOT / '.github/workflows/iphone.yml').read_text()
        self.assertIn('?*/interruptions|?*/versions|?*/soak)', workflow)
        app_tier = (ROOT / 'scripts/verify.sh').read_text().split('if runs app; then')[1].split('\nfi\n')[0]
        self.assertIn('  step bash scripts/test_phone_link.sh --interruptions\n', app_tier)
        self.assertIn('  step bash scripts/test_phone_versions.sh\n', app_tier)
        hour = 'soak) scripts/test_phone_link.sh --soak 3600 ;;'
        self.assertIn(hour, workflow)
        self.assertIn(hour, (ROOT / '.github/workflows/runtime.yml').read_text())

    def soaking(self, tools='rust 1', breaks=False, load=(3,), worst=20, run='1', report=None):
        """The real soak stage on a made-up source; (what it said, how often it ran)."""
        source, ran = Path(self.folder), []
        release = Pretend(self.folder, GitHub())

        def run_script(log, *command):
            ran.append(command)
            if run:
                (source / 'build/Soak' / run).mkdir(parents=True, exist_ok=True)
                (source / 'build/Soak' / run / 'report.json').write_text(
                    json.dumps({'load_max': worst, 'failures': ['too slow'] if breaks else []}) if report is None else report)
            if breaks:
                raise Stop('exit 1')
        release.run_script = run_script

        def output(*command, cwd=None):
            return tools if command[0] == 'bash' else {'HEAD^{tree}': 'tree', 'HEAD': 'c' * 40}.get(command[2], '')
        loads = iter(load)
        with mock.patch.object(pipeline, 'output', output), mock.patch.object(pipeline.os, 'cpu_count', lambda: 18), \
                mock.patch.object(pipeline.os, 'getloadavg', lambda: (next(loads), 0, 0)), \
                mock.patch.object(pipeline.time, 'sleep', lambda _: None), contextlib.redirect_stdout(io.StringIO()):
            try:
                return pipeline.Release.soak(release), len(ran)
            except Stop as why:
                return str(why), len(ran)

    def test_a_soak_counts_again_only_for_the_same_files_and_tools(self):
        self.assertEqual(self.soaking(breaks=True), ('exit 1; too slow', 1))
        said, ran = self.soaking()
        self.assertEqual((ran, 'same files' in said), (1, False), 'a failed one is never kept')
        said, ran = self.soaking()
        self.assertEqual((ran, 'same files' in said), (0, True))
        self.assertTrue((Path(self.folder) / 'soak/1/report.json').exists(), 'its report travels with the candidate')
        kept = Path(self.folder) / 'build/soak-passed/tree/soak'
        (Path(self.folder) / 'build/Soak/0').mkdir()  # an earlier run, one that failed
        kept.rename(kept.with_name('gone'))
        self.assertEqual(self.soaking()[1], 1, 'a record without its report is no pass')
        self.assertEqual([run.name for run in kept.iterdir()], ['1'])
        self.assertEqual(self.soaking(tools='rust 2')[1], 1)
        record = Path(self.folder) / 'build/soak-passed/tree/record.json'
        for broken in ('', '{'):
            record.write_text(broken)
            self.assertEqual(self.soaking(tools='rust 2')[1], 1)

    def test_a_soak_waits_for_a_quiet_mac_and_says_when_it_was_busy(self):
        said, ran = self.soaking(load=[50, 34, 17])
        self.assertEqual((said, ran), ('The runtime held up under load for 15 minutes', 1))
        said, ran = self.soaking(tools='rust 2', load=[50] * 60)
        self.assertEqual(ran, 0)
        self.assertIn('too busy', said)
        self.assertEqual(self.soaking(tools='rust 2', breaks=True, worst=93.2, run='2')[0],
                         'exit 1; too slow; the load reached 93 on 18 cores, which may be why')
        self.assertEqual(self.soaking(tools='rust 2', breaks=True, worst=23.4, run='3')[0], 'exit 1; too slow')
        # Stopped before its first sample, or before any report: the plain reason stays.
        self.assertEqual(self.soaking(tools='rust 2', breaks=True, worst=None, run='4')[0], 'exit 1; too slow')
        for number, report in enumerate(('', '{', '[]', 'null', '{"load_max": "high"}'), 5):
            self.assertEqual(self.soaking(tools='rust 2', breaks=True, run=str(number), report=report)[0], 'exit 1', report)
        self.assertEqual(self.soaking(tools='rust 2', breaks=True, run=None)[0], 'exit 1', 'an older run\'s load is not this one\'s')

    def test_what_the_mac_lacks_is_said_at_once_and_first(self):
        class Unready(Pretend):
            checks = (lambda: 'plug the Mac in', lambda: None, lambda: 'open the lid')
        github = GitHub()
        release = Unready(self.folder, github)
        said = self.play(release, resume=True)
        self.assertIn('plug the Mac in; open the lid', said)
        self.assertEqual((release.ran, github.log), ([], []))
        # Published halfway: what's left needs no test, so nothing is asked.
        release.state['done'] = {stage: {'said': 'fine', 'seconds': 1} for stage in pipeline.BEFORE}
        self.assertIsNone(self.play(release, resume=True))

    def test_each_check_of_the_mac_can_fail(self):
        answers = {}

        def said(*command, timeout=0):
            return next((answer for words, answer in answers.items() if words in ' '.join(command)), (0, 'AC Power'))
        with mock.patch.object(ready, 'said', said), mock.patch.object(ready.shutil, 'which', lambda name, path=None: name != 'docker' and name != 'podman'):
            self.assertEqual(ready.problems([c for c in ready.RELEASE if c is not ready.room]), [])
            for check, words, answer in ((ready.power, 'pmset', (0, "Now drawing from 'Battery Power'")),
                                         (ready.lid, 'ioreg', (0, '"AppleClamshellState" = Yes')),
                                         (ready.signing, 'codesign', (1, 'no identity found')),
                                         (ready.notary, 'notarytool', (69, 'HTTP status code: 403. A required agreement is missing')),
                                         (ready.update_key, 'security', (44, 'not found')),
                                         (ready.containers, 'container system', (1, 'not running'))):
                answers.clear()
                answers[words] = answer
                self.assertEqual(len(ready.problems([check])), 1, check.__name__)
        with mock.patch.object(ready.shutil, 'which', lambda name, path=None: None):
            self.assertEqual(len(ready.problems([ready.tools, ready.containers])), 2)
        with mock.patch.object(ready.shutil, 'disk_usage', lambda _: mock.Mock(free=5e9)):
            self.assertIn('5 GB left', ready.room())
        self.assertIn('Developer ID Application', ready.setting('IDENTITY'))
        self.assertTrue(ready.setting('NOTARY_PROFILE'))
        self.assertEqual(ready.said('sleep', '5', timeout=0.1)[0], 1, 'a hang is a failure')

    def prepare(self, github='success', fails=(), passed=None, moved=False, held='refs/heads/main', error=Stop):
        """`prepare` with stand-ins; (what it raised, the commands it gave)."""
        commands, home = [], Path(self.folder)
        prepared = pipeline.Prepared.__new__(pipeline.Prepared)
        prepared.main, prepared.rc, prepared.state, prepared.out = home, 'prepare', None, home / 'out'
        prepared.checks = Pretend.checks
        heads = iter(['c' * 40, 'e' * 40 if moved else 'c' * 40])
        prepared.latest_main = lambda: next(heads)
        prepared.releasable = lambda commit: ('9.9.9', '1', 'New.')
        prepared.tested, prepared.check_source = lambda commit: passed, lambda: None
        for stage in ('regression', 'soak'):
            def test(stage=stage):
                commands.append(stage)
                if stage in fails:
                    raise error(f'{stage} broke')
                return 'fine'
            setattr(prepared, stage, test)

        def output(*command, cwd=None):
            if command[1] == 'for-each-ref':
                return held
            commands.append(' '.join(command[:3]))
            return 'https://github.com/x/actions/runs/5'

        def api(path):
            return {'workflow_runs': []} if 'head_sha=' in path else tests_run(conclusion=github)
        said = io.StringIO()
        with mock.patch.multiple(pipeline, api=api, output=output), mock.patch.object(pipeline.Path, 'home', lambda: home), \
                mock.patch.object(ready, 'RELEASE', prepared.checks), contextlib.redirect_stdout(said):
            try:
                prepared.prepare()
            except Stop as why:
                return str(why), commands, said.getvalue()
        return None, commands, said.getvalue()

    def test_preparing_runs_every_test_and_releases_nothing(self):
        why, commands, said = self.prepare()
        self.assertIsNone(why)
        self.assertEqual(commands, ['git worktree add', 'gh workflow run', 'regression', 'soak', 'git worktree remove'])
        self.assertIn('Everything passed', said)
        self.assertNotIn('gh workflow run', self.prepare(passed=5)[1], 'what passed on GitHub isn\'t run again')
        self.assertIn('main has moved', self.prepare(moved=True)[2])

    def test_a_failed_preparation_names_everything_and_keeps_its_folder(self):
        why, commands, said = self.prepare(github='failure', fails=['regression'])
        self.assertIn('2 of 3 failed', why)
        self.assertIn('regression broke', why)
        self.assertIn('https://runs/5', why)
        self.assertIn('soak', commands)
        self.assertNotIn('git worktree remove', commands)
        self.assertNotIn('Everything passed', said)
        why, commands, _ = self.prepare(fails=['soak'], error=OSError)
        self.assertIn('1 of 3 failed', why)

    def test_a_fix_committed_where_the_tests_failed_is_kept(self):
        (Path(self.folder) / 'Developer/atlas-prepare').mkdir(parents=True)
        why, commands, _ = self.prepare(held='')
        self.assertIn('on no branch', why)
        self.assertEqual(commands, [])
        self.assertEqual(self.prepare()[1][:2], ['git worktree remove', 'git worktree add'])

    def test_a_failed_step_fails_the_candidate(self):
        folder = Path(self.folder)
        for name in ('build', 'inspect', 'package', 'upgrade', 'embedded-checks'):
            (folder / f'{name}.sh').write_text(f'[ "$FAIL" != {name} ]\n')
            (folder / f'{name}.sh').chmod(0o755)
        (folder / 'candidate.sh').write_text((ROOT / 'scripts/release/candidate.sh').read_text())
        (folder / 'common.sh').write_text(f'RC=1 SOURCE=/ OUT={folder} APP=/ SCRIPTS={folder}\n')
        for name in ('inspect.txt', 'package.txt', 'upgrade-probe.log', 'embedded.txt'):
            (folder / name).write_text('')
        for fail in ('', 'build', 'inspect', 'package', 'upgrade', 'embedded-checks'):
            code = subprocess.run(['bash', folder / 'candidate.sh'], env={**os.environ, 'FAIL': fail}, capture_output=True).returncode
            self.assertEqual(code, 1 if fail else 0, fail)


if __name__ == '__main__':
    unittest.main()
