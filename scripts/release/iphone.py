#!/usr/bin/env python3
"""An iPhone app release with one command, shown on one GitHub page
(docs/RELEASE_PACKAGING.md, "The iPhone app's pipeline"). Run on the release Mac, only on
the user's word:

  scripts/release/iphone.py start [--rehearsal]
  scripts/release/iphone.py resume --build 2
  scripts/release/iphone.py status --build 2

`start` freezes origin's `main`, whose Xcode project names the version and the build, in a
worktree of its own and starts the "Release iPhone" workflow there. The Mac archives and
signs the app; once GitHub's tests passed and the user approved on the page, it uploads
that archive to TestFlight. Everything else is pipeline.py's: it stops at the first
failure, `resume` goes on from there, and what is done is kept in build/iPhone<build>/."""
import argparse
import hashlib
import os
import plistlib
import re
import shutil
import sys
from pathlib import Path

import pipeline
from pipeline import Stop, output

PROJECT = 'noon-phone/NoonPhone.xcodeproj'
BUNDLE = 'dev.thenoonlight.noon'
TEAM = '68YAY3V65J'
REHEARSAL = 900
# What the app carries: its live card and what opens its notifications.
EXTENSIONS = {'NoonCard': '.card', 'NoonAlerts': '.alerts'}
SENT, SENDING = 'Upload succeeded', 'Starting upload'
# Where the app keeps the key to its notifications, for both to read: without it a live
# card can't say who needs you (PhonePushKey).
GROUP = 'group.dev.thenoonlight.noon'
# Apple's refusals of a build number it already has.
TAKEN = re.compile(r'previously uploaded|already been (?:used|uploaded)|redundant binary', re.I)


def next_build(named, uploaded):
    """The project's (version, build), if TestFlight can take it after `uploaded` builds."""
    if len(named) != 1:
        raise Stop(f'the iPhone project names more than one version: {sorted(named)}')
    version, build = next(iter(named))
    if int(build) <= max(uploaded, default=0):
        raise Stop(f'build {build} was uploaded already: raise CURRENT_PROJECT_VERSION in {PROJECT}')
    return version, int(build)


def app_problems(info, version, build, bundle=BUNDLE):
    wanted = {'CFBundleIdentifier': bundle, 'CFBundleShortVersionString': version, 'CFBundleVersion': str(build)}
    return [f'{key} is {info.get(key)}, not {value}' for key, value in wanted.items() if info.get(key) != value]


def group_problems(rights, name):
    return [] if GROUP in rights.get('com.apple.security.application-groups', []) else [f'{name} isn\'t in {GROUP}']


def digest(folder):
    """One checksum for everything in `folder`: names, contents and links."""
    whole = hashlib.sha256()
    for path in sorted(folder.rglob('*')):
        if path.is_symlink():
            what = 'link ' + os.readlink(path)
        elif path.is_file():
            what = pipeline.sha256(path)
        else:
            continue
        whole.update(f'{path.relative_to(folder)}\0{what}\0'.encode())
    return whole.hexdigest()


def arrived(logs):
    """Whether Apple has this very build, from each attempt's log in order: one says so, or
    Apple's first refusal of the number came after an attempt that was sending it (before
    that, someone else's upload took the number)."""
    if any(SENT in log for log in logs):
        return True
    refused = next((n for n, log in enumerate(logs) if TAKEN.search(log)), 0)
    return any(SENDING in log for log in logs[:refused])


class IPhoneRelease(pipeline.Release):
    before, after = ['archive'], ['upload']
    page_file = 'iphone.yml'
    name = 'Noon for iPhone'

    def __init__(self, build):
        super().__init__(build)
        self.use(build)

    def use(self, build):
        self.rc = build
        self.out = self.main / 'build' / f'iPhone{build}'
        self.file = self.out / 'pipeline.json'
        self.state = pipeline.json.loads(self.file.read_text()) if self.file.exists() else None

    archived = property(lambda self: self.out / 'Noon.xcarchive')

    def inputs(self):
        return '-f', f'version={self.state["version"]}', '-f', f'build={self.state["build"]}'

    def archive(self):
        self.run_script('notices.log', 'python3', 'scripts/generate-notices.py', '--check')
        self.run_script('framework.log', 'bash', 'scripts/build-noon-link-xcframework.sh')
        self.run_script('archive.log', 'xcodebuild', '-project', PROJECT, '-scheme', 'NoonPhone', '-configuration', 'Release',
                        '-destination', 'generic/platform=iOS', '-derivedDataPath', self.out / 'DerivedData',
                        '-archivePath', self.archived, '-allowProvisioningUpdates', 'archive')
        # The package Apple gets, made here once to see it: the upload signs the archive the same way.
        self.package('package.log', 'export')
        shutil.rmtree(self.out / 'package', ignore_errors=True)
        output('ditto', '-x', '-k', str(self.out / 'export/Noon.ipa'), str(self.out / 'package'))
        app = self.out / 'package/Payload/Noon.app'
        output('codesign', '--verify', '--strict', '--deep', str(app))
        problems = []
        for folder, bundle in ((app, BUNDLE), *((app / f'PlugIns/{name}.appex', BUNDLE + end) for name, end in EXTENSIONS.items())):
            if not (folder / 'Info.plist').exists():
                raise Stop(f'{folder.name} isn\'t in the app')
            problems += app_problems(plistlib.loads((folder / 'Info.plist').read_bytes()), self.state['version'],
                                     self.state['build'], bundle)
            rights = plistlib.loads(output('codesign', '-d', '--entitlements', '-', '--xml', str(folder)).encode())
            problems += group_problems(rights, folder.name)
            if folder == app and rights.get('aps-environment') != 'production':
                problems.append(f'its notifications are for {rights.get("aps-environment")}, not production')
        if problems:
            raise Stop('; '.join(problems))
        self.state['archive'] = digest(self.archived / 'Products')
        return f'Built and signed {self.state["version"]} ({self.state["build"]})'

    def package(self, log, destination):
        """The archive signed for the App Store: into a file, or straight to Apple."""
        options = self.out / f'{destination}.plist'
        options.write_bytes(plistlib.dumps({
            'method': 'app-store-connect', 'destination': destination, 'teamID': TEAM, 'signingStyle': 'automatic',
            'manageAppVersionAndBuildNumber': False, 'uploadSymbols': True}))
        self.run_script(log, 'xcodebuild', '-exportArchive', '-archivePath', self.archived,
                        '-exportOptionsPlist', options, '-exportPath', self.out / destination, '-allowProvisioningUpdates')

    def upload(self):
        """A build number goes to Apple once. An upload that was cut off may have arrived:
        each attempt keeps its log, and a later one says when Apple has it already."""
        where = f'{self.state["version"]} ({self.state["build"]}) is with Apple; TestFlight has it once processed'
        logs = [log.read_text(errors='replace') for log in
                sorted(self.out.glob('upload-*.log'), key=lambda log: int(log.stem[7:]))]
        if arrived(logs):
            return where
        # Xcode notes each upload in the archive's own Info.plist, so only the app counts.
        if digest(self.archived / 'Products') != self.state['archive']:
            raise Stop('the archive is not the one that was built and approved')
        log = f'upload-{len(logs) + 1}.log'
        failed = None
        try:
            self.package(log, 'upload')
        except Stop as why:
            failed = why
        if arrived([*logs, (self.out / log).read_text(errors='replace')]):
            return where
        raise failed or Stop(f'Apple didn\'t confirm the upload; see build/{self.out.name}/{log}')

    def uploaded(self):
        """The builds this Mac sent; the first went by hand on December 21."""
        builds = [1]
        for file in (self.main / 'build').glob('iPhone*/pipeline.json'):
            state = pipeline.json.loads(file.read_text())
            if 'upload' in state['done'] and not state['rehearsal']:
                builds.append(state['build'])
        return builds

    def start(self, rehearsal, fail):
        output('git', 'fetch', '-q', 'origin', 'main', cwd=self.main)
        commit = output('git', 'rev-parse', 'FETCH_HEAD', cwd=self.main)
        named = pipeline.project_versions(output('git', 'show', f'{commit}:{PROJECT}/project.pbxproj', cwd=self.main))
        version, build = next_build(named, [] if rehearsal else self.uploaded())
        if not rehearsal:
            if output('git', 'rev-parse', 'main', cwd=self.main) != commit:
                raise Stop('the local main and origin\'s main differ')
            self.use(build)
        if self.state:
            raise Stop(f'{self.out.name} was started already: use resume --build {self.rc}')
        source = Path.home() / 'Developer' / f'atlas-iphone{self.rc}'
        if source.exists():
            raise Stop(f'{source} exists already')
        self.out.mkdir(parents=True, exist_ok=True)
        self.state = {'version': version, 'build': build, 'commit': commit, 'run': None, 'rehearsal': rehearsal,
                      'fail': fail, 'source': str(source), 'done': {}}
        if not rehearsal:
            output('git', 'worktree', 'add', '-q', '--detach', str(source), commit, cwd=self.main)
        self.save()
        self.begin_workflow()
        print(f'{self.name} {version} ({build}) at {commit[:8]}: {self.page()}', flush=True)
        self.go()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('what', choices=['start', 'resume', 'status'])
    parser.add_argument('--build', type=int, help='which one; start reads it from the Xcode project')
    parser.add_argument('--rehearsal', action='store_true', help=f'nothing built or uploaded; kept as build {REHEARSAL}, or --build')
    parser.add_argument('--fail', choices=IPhoneRelease.before + IPhoneRelease.after,
                        help='a rehearsal\'s stage that fails the first time')
    args = parser.parse_args()
    if args.fail and not args.rehearsal:
        parser.error('--fail is for a rehearsal')
    if args.what == 'start' and args.build and not args.rehearsal:
        parser.error('start takes the build from the Xcode project')
    if args.what != 'start' and not args.build:
        parser.error(f'{args.what} needs --build')
    return pipeline.run(lambda: IPhoneRelease(args.build or REHEARSAL), args.what,
                        lambda release: release.start(args.rehearsal, args.fail))


if __name__ == '__main__':
    sys.exit(main())
