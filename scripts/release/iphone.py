#!/usr/bin/env python3
"""An iPhone app release with one command, all of it on GitHub
(docs/RELEASE_PACKAGING.md, "The iPhone app's release"). Only on the user's word:

  scripts/release/iphone.py start [--rehearsal]

It starts the "Release iPhone" workflow on origin's `main`, whose Xcode project names the
version and the build, and says where its page is. There GitHub runs the tests and builds
the app; once the user approved, it signs the app and uploads it to App Store Connect, for
TestFlight and the App Store alike. Submitting it for review is the user's click there. This
computer isn't needed after that. After a failure: "Re-run failed jobs" on the page, or a
new build number when the source changes. `--rehearsal` does it all but the upload."""
import argparse
import re
import sys

import pipeline
from iphone_build import PARTS, PROJECT, SECRETS
from pipeline import ENVIRONMENT, REPO, Stop, api, output

PAGE = 'iphone.yml'
# The first went by hand, from the maintainer's Mac, on December 21, 2026.
BY_HAND = [1]


def next_build(named, uploaded):
    """The project's (version, build), if App Store Connect can take it after `uploaded` builds."""
    if len(named) != 1:
        raise Stop(f'the iPhone project names more than one version: {sorted(named)}')
    version, build = next(iter(named))
    if int(build) <= max(uploaded, default=0):
        raise Stop(f'build {build} was uploaded already: raise CURRENT_PROJECT_VERSION in {PROJECT}')
    return version, int(build)


def builds(runs, *states):
    """The builds of the real releases among GitHub's `runs` in one of `states`."""
    named = [re.fullmatch(r'Release iPhone \S+ \((\d+)\)', run['display_title'])
             for run in runs if (run['conclusion'] or 'under way') in states]
    return [int(name[1]) for name in named if name]


class IPhoneRelease(pipeline.Release):
    def __init__(self):
        self.main, self.state = pipeline.main_checkout(), None

    def start(self, rehearsal):
        commit = self.latest_main()
        named = pipeline.project_versions(output('git', 'show', f'{commit}:{PROJECT}/project.pbxproj', cwd=self.main))
        runs = api(f'repos/{REPO}/actions/workflows/{PAGE}/runs?per_page=100')['workflow_runs']
        version, build = next_build(named, [] if rehearsal else BY_HAND + builds(runs, 'success'))
        if not rehearsal:
            pipeline.check_dependencies(commit)
        if not rehearsal and build in builds(runs, 'under way'):
            raise Stop(f'build {build} has a release under way: https://github.com/{REPO}/actions/workflows/{PAGE}')
        there = {secret['name'] for secret in
                 api(f'repos/{REPO}/environments/{ENVIRONMENT}/secrets?per_page=100')['secrets']}
        if missing := sorted({*SECRETS, *(part[3] for part in PARTS)} - there):
            raise Stop(f'GitHub lacks {", ".join(missing)}: the user runs scripts/release/iphone_keys.py')
        tested = self.tested(commit)
        run = pipeline.dispatch(PAGE, '-f', f'version={version}', '-f', f'build={build}',
                                '-f', f'rehearsal={str(rehearsal).lower()}', *(('-f', f'tested={tested}') if tested else ()))
        page = f'https://github.com/{REPO}/actions/runs/{run}'
        if api(f'repos/{REPO}/actions/runs/{run}')['head_sha'] != commit:
            output('gh', 'run', 'cancel', str(run), '-R', REPO)
            raise Stop('main moved in between: start again')
        print(f'{"Rehearsal of " if rehearsal else ""}Noon for iPhone {version} ({build}) at {commit[:8]}: {page}')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('what', choices=['start'])
    parser.add_argument('--rehearsal', action='store_true', help='everything but the upload')
    args = parser.parse_args()
    try:
        IPhoneRelease().start(args.rehearsal)
    except Stop as why:
        print(f'release: {why}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
