#!/usr/bin/env python3
"""scripts/release/pipeline.py and wait_for_mac.py without GitHub, a build or a
release: what they read and write, whose approval counts, and the order of the stages
through a failure and a resume."""
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts/release'))
import pipeline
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


class Rehearsed(pipeline.Release):
    """A release whose GitHub is this object and whose stages only say they ran."""

    def __init__(self, folder, fail=()):
        self.main, self.rc, self.out = Path(folder), 900, Path(folder)
        self.file = self.out / 'pipeline.json'
        self.state = json.loads(self.file.read_text()) if self.file.exists() else {
            'rc': 900, 'version': '9.9.9', 'build': 1, 'commit': 'c' * 40, 'run': 7, 'rehearsal': False,
            'source': folder, 'done': {}, 'final': NEW}
        self.fail, self.ran, self.said, self.reruns = set(fail), [], [], 0
        for stage in pipeline.BEFORE + pipeline.AFTER:
            setattr(self, stage, lambda stage=stage: self.stage(stage))

    def stage(self, name):
        self.ran.append(name)
        if name in self.fail:
            raise Stop(f'{name} broke')
        return 'fine'

    def report(self, stage, state, description):
        self.said.append((stage, state))

    def wait_for_approval(self):
        self.ran.append('approval')

    def rerun_failed(self):
        self.reruns += bool(self.state.pop('failed', False))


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

    def test_the_stages_run_in_order_with_the_approval_between(self):
        with tempfile.TemporaryDirectory() as folder:
            release = Rehearsed(folder)
            release.go()
            self.assertEqual(release.ran, [*pipeline.BEFORE, 'approval', *pipeline.AFTER])
            self.assertIn('PUBLISHED', (Path(folder) / 'gates.txt').read_text())

    def test_a_failure_stops_ends_the_later_jobs_and_resumes_where_it_was(self):
        with tempfile.TemporaryDirectory() as folder:
            release = Rehearsed(folder, fail=['regression'])
            with self.assertRaises(Stop):
                release.go()
            self.assertEqual(release.ran, ['candidate', 'regression'])
            self.assertEqual(release.said[-2:], [('regression', 'failure'), ('soak', 'failure')])
            self.assertFalse((Path(folder) / 'gates.txt').exists())
            again = Rehearsed(folder)
            os.system(f'git init -q "{folder}" && echo "*" > "{folder}/.gitignore"')
            again.resume()
            self.assertEqual(again.ran, ['regression', 'soak', 'approval', *pipeline.AFTER])
            self.assertEqual(again.reruns, 1)

    def test_nothing_after_the_approval_runs_without_it(self):
        with tempfile.TemporaryDirectory() as folder:
            release = Rehearsed(folder)

            def refused():
                raise Stop('rejected')
            release.wait_for_approval = refused
            with self.assertRaises(Stop):
                release.go()
            self.assertEqual(release.ran, pipeline.BEFORE)

    def test_a_rehearsal_does_nothing(self):
        with tempfile.TemporaryDirectory() as folder:
            release = Rehearsed(folder)
            release.state['rehearsal'] = True
            release.go()
            self.assertEqual(release.ran, ['approval'])
            self.assertNotIn('PUBLISHED', (Path(folder) / 'gates.txt').read_text())


if __name__ == '__main__':
    unittest.main()
