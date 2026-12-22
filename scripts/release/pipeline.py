#!/usr/bin/env python3
"""A Noon release with one command, shown on one GitHub page (docs/RELEASE_PACKAGING.md,
"The pipeline"). Run on the release Mac, only on the user's word:

  scripts/release/pipeline.py start --rc 27 --version 0.6.1 --build 12 [--rehearsal]
  scripts/release/pipeline.py resume --rc 27
  scripts/release/pipeline.py status --rc 27

`start` freezes origin's `main` in a worktree of its own, starts the Release workflow at
that commit and runs the Mac's stages in order: the candidate, the full regression and
the soak; then, once the tests on GitHub passed and the user approved on the page,
notarization, the release and the website and Homebrew. It stops at the first failure.
`resume` goes on from the stage that failed, on the same commit; a change to the source
needs a new candidate. `--rehearsal` goes through every stage and the approval with
nothing built, signed or published.

What is done is kept in build/RC<n>/pipeline.json, beside each stage's logs. Approving
is the user's own click: never an agent's (AGENTS.md)."""
import argparse
import fcntl
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

REPO = 'snehith01001110/noon'
OWNER = REPO.split('/')[0]
RELEASES = f'{OWNER}/noon-releases'
SITE = f'{OWNER}/theNoonLight'
TAP = f'{OWNER}/homebrew-noon'
SITE_URL = 'https://thenoonlight.com/'
ENVIRONMENT = 'release'
SCRIPTS = Path(__file__).resolve().parent
BEFORE = ['candidate', 'regression', 'soak']
AFTER = ['notarize', 'publish', 'site']


class Stop(Exception):
    """The release can't go on; the message says why, for the user."""


def output(*command, cwd=None):
    done = subprocess.run(command, cwd=cwd, capture_output=True, text=True)
    if done.returncode != 0:
        raise Stop(f'{" ".join(map(str, command[:4]))}… failed: {(done.stderr or done.stdout).strip()[-600:]}')
    return done.stdout.strip()


def api(path, *arguments):
    return json.loads(output('gh', 'api', path, *arguments) or 'null')


def sha256(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as file:
        for block in iter(lambda: file.read(1 << 20), b''):
            digest.update(block)
    return digest.hexdigest()


# What can be judged without GitHub or a build (scripts/test_release_pipeline.py).

def notes_for(guide, version):
    """The section "## <version> release notes" of docs/RELEASE_USER_GUIDE.md."""
    found = re.search(rf'^## {re.escape(version)} release notes\n(.*?)(?=^## |\Z)', guide, re.M | re.S)
    if not found or not found[1].strip():
        raise Stop(f'docs/RELEASE_USER_GUIDE.md has no "## {version} release notes".')
    return found[1].strip() + '\n'


def project_versions(project):
    """Every (version, build) the Xcode project's configurations name."""
    return set(zip(re.findall(r'MARKETING_VERSION = ([^;]+);', project),
                   re.findall(r'CURRENT_PROJECT_VERSION = ([^;]+);', project)))


def replace_each(text, rules):
    """Each rule's pattern replaced; it must be there exactly as often as it says."""
    for pattern, new, times in rules:
        text, count = re.subn(pattern, lambda _: new, text)
        if count != times:
            raise Stop(f'expected {times} of /{pattern}/, found {count}: nothing was pushed')
    return text


def site_page(page, version, digest):
    return replace_each(page, [
        (r'"softwareVersion": "[0-9.]+"', f'"softwareVersion": "{version}"', 1),
        (r'Version [0-9.]+ · macOS', f'Version {version} · macOS', 1),
        (r'SHA-256 · version [0-9.]+', f'SHA-256 · version {version}', 1),
        (r'<code>[0-9a-f]{64}</code>', f'<code>{digest}</code>', 1)])


def cask(text, version, digest):
    return replace_each(text, [(r'version "[0-9.]+"', f'version "{version}"', 1),
                               (r'sha256 "[0-9a-f]{64}"', f'sha256 "{digest}"', 1)])


def approved(approvals, owner=OWNER):
    """Whether the owner approved the `release` environment. Any rejection ends the
    candidate, a later approval included."""
    ours = [a for a in approvals if any(e['name'] == ENVIRONMENT for e in a.get('environments', []))]
    if any(a['state'] == 'rejected' for a in ours):
        raise Stop('The release was rejected on GitHub: this candidate ends here.')
    return any(a['state'] == 'approved' and (a.get('user') or {}).get('login') == owner for a in ours)


class Release:
    def __init__(self, rc):
        common = output('git', '-C', str(SCRIPTS), 'rev-parse', '--path-format=absolute', '--git-common-dir')
        self.main = Path(common).parent
        self.rc = rc
        self.out = self.main / 'build' / f'RC{rc}'
        self.file = self.out / 'pipeline.json'
        self.state = json.loads(self.file.read_text()) if self.file.exists() else None

    def save(self):
        temporary = self.file.with_suffix('.tmp')
        temporary.write_text(json.dumps(self.state, indent=1) + '\n')
        temporary.replace(self.file)

    source = property(lambda self: Path(self.state['source']))
    rehearsal = property(lambda self: self.state['rehearsal'])
    final = property(lambda self: self.out / 'final' / 'Noon.zip')

    # GitHub

    def report(self, stage, state, description):
        # The page is public: this Mac's folders stay out of it.
        description = ' '.join(description.replace(str(Path.home()), '~').split())
        print(f'{time.strftime("%H:%M:%S")}  {stage}: {description}', flush=True)
        output('gh', 'api', f'repos/{REPO}/statuses/{self.state["commit"]}', '-f', f'state={state}',
               '-f', f'context=release/{self.state["run"]}/{stage}', '-f', f'description={description[:140]}',
               '-f', f'target_url={self.page()}')

    def page(self):
        return f'https://github.com/{REPO}/actions/runs/{self.state["run"]}'

    def workflow(self):
        """The release's own run: the Release workflow, at the frozen commit."""
        run = api(f'repos/{REPO}/actions/runs/{self.state["run"]}')
        if run['head_sha'] != self.state['commit'] or run['path'].split('@')[0] != '.github/workflows/release.yml':
            raise Stop(f'run {self.state["run"]} is not the Release workflow at {self.state["commit"][:8]}')
        return run

    def begin_workflow(self):
        s = self.state
        printed = output('gh', 'workflow', 'run', 'release.yml', '-R', REPO, '--ref', 'main',
                         '-f', f'version={s["version"]}', '-f', f'rc={self.rc}', '-f', f'rehearsal={"true" if s["rehearsal"] else "false"}')
        found = re.search(r'/actions/runs/(\d+)', printed)
        if not found:
            raise Stop(f'GitHub started the workflow without naming its run: {printed[:200]}')
        s['run'] = int(found[1])
        self.save()
        try:
            self.workflow()
        except Stop:
            output('gh', 'run', 'cancel', str(s['run']), '-R', REPO)
            raise

    def wait_for_approval(self):
        told = False
        while True:
            run = self.workflow()
            if approved(api(f'repos/{REPO}/actions/runs/{run["id"]}/approvals')):
                return
            if run['status'] == 'completed':
                raise Stop(f'The run on GitHub ended ({run["conclusion"]}) before an approval. See {self.page()}, '
                           'then resume.')
            if run['status'] == 'waiting' and not told:
                told = True
                print(f'Everything passed. Waiting for the user to approve: {self.page()}', flush=True)
            time.sleep(20)

    # The Mac's stages. Each raises Stop when it fails and returns what the page says.

    def run_script(self, log, *command, env=None):
        """A command with a release run's environment: awake, and without this
        terminal's or Noon's own variables."""
        clean = {k: v for k, v in os.environ.items()
                 if not k.startswith(('GIT_TRACE2', 'ATLAS_')) and k not in ('TERM_PROGRAM', 'TERM_PROGRAM_VERSION', 'TERM_SESSION_ID')}
        clean.update(env or {})
        with open(self.out / log, 'w') as file:
            code = subprocess.run(['caffeinate', '-i', *map(str, command)], cwd=self.source, env=clean,
                                  stdout=file, stderr=subprocess.STDOUT).returncode
        if code != 0:
            raise Stop(f'exit {code}; see build/RC{self.rc}/{log}')

    def script(self, name, log, env=None):
        self.run_script(log, self.source / 'scripts/release' / name, '--rc', self.rc, '--source', self.source,
                        '--out', self.out, env=env)

    def candidate(self):
        self.script('candidate.sh', 'candidate-driver.log')
        zips = list(self.out.glob('Noon-*-signed-*.zip'))
        if len(zips) != 1:
            raise Stop(f'expected one signed ZIP in build/RC{self.rc}, found {len(zips)}')
        self.state['signed'] = {'name': zips[0].name, 'sha256': sha256(zips[0])}
        return f'Built, signed and inspected; opens {self.state["old"]} older versions\' data'

    def regression(self):
        self.script('verify-run.sh', 'verify-driver.log', env={'ATLAS_SUITE_JOBS': '4'})
        return (self.out / 'verify-result.txt').read_text().strip().split(' at ')[0]

    def soak(self):
        self.run_script('soak.log', self.source / 'scripts/verify.sh', 'soak')
        shutil.copytree(self.source / 'build/Soak', self.out / 'soak', dirs_exist_ok=True)
        return 'The runtime held up under load for 15 minutes'

    def notarize(self):
        signed = self.state['signed']
        if sha256(self.out / signed['name']) != signed['sha256']:
            raise Stop('the signed ZIP is not the one that was built and approved')
        self.script('notarize.sh', 'notarize-driver.log')
        report = (self.out / 'notarize.txt').read_text()
        bad = re.findall(r'.*exit [1-9]\d*', report)
        if bad or 'contents identical' not in report or 'status: Accepted' not in report:
            raise Stop(f'notarization didn\'t pass: {"; ".join(bad) or "see notarize.txt"}')
        self.state['final'] = sha256(self.final)
        return 'Accepted by Apple and stapled'

    def check_final(self):
        if sha256(self.final) != self.state['final']:
            raise Stop('final/Noon.zip is not the notarized one')
        return self.state['final']

    def publish(self):
        s, digest, tag = self.state, self.check_final(), f'v{self.state["version"]}'
        notes = self.out / 'release-notes.md'
        appcast = self.final.parent / 'appcast.xml'
        exists = subprocess.run(['gh', 'release', 'view', tag, '-R', RELEASES], capture_output=True).returncode == 0
        if not exists:
            self.report('publish', 'pending', 'Signing the update (macOS may ask on the Mac)')
            self.run_script('appcast.log', self.source / 'scripts/make-appcast.sh', '--zip', self.final,
                            '--version', s['version'], '--notes', notes)
            body = self.out / 'release-body.md'
            body.write_text(f'{notes.read_text()}\n---\n\nApple silicon. `Noon.zip` SHA-256: `{digest}`\n')
            output('gh', 'release', 'create', tag, str(self.final), str(appcast), '-R', RELEASES, '--title',
                   f'Noon {s["version"]}', '--notes-file', str(body), '--latest')
        # Whether made now or before an interruption: what anyone downloads is what was approved.
        with tempfile.TemporaryDirectory() as folder:
            for name in ('Noon.zip', 'appcast.xml'):
                output('curl', '-sfL', '--retry', '5', '--retry-all-errors', '-o', f'{folder}/{name}',
                       f'https://github.com/{RELEASES}/releases/latest/download/{name}')
            if sha256(f'{folder}/Noon.zip') != digest or sha256(f'{folder}/appcast.xml') != sha256(appcast):
                raise Stop(f'the download from {tag} is not what was published')
            signature = re.search(r'edSignature="([^"]+)"', Path(folder, 'appcast.xml').read_text())[1]
            key = output('/usr/libexec/PlistBuddy', '-c', 'Print :SUPublicEDKey',
                         str(self.final.parent / 'extract/Noon.app/Contents/Info.plist'))
            output('xcrun', 'swift', str(self.source / 'scripts/sparkle-ed25519.swift'), 'verify', key, signature,
                   f'{folder}/Noon.zip')
        return f'{tag} is the latest; its download and update signature are right'

    def push_edit(self, folder, repository, edits):
        clone = Path(folder, repository.split('/')[1])
        output('gh', 'repo', 'clone', repository, str(clone), '--', '-q', '--depth', '1')
        for name, edit in edits:
            path = clone / name
            path.write_text(edit(path.read_text(), self.state['version'], self.state['final']))
        if output('git', 'status', '--porcelain', cwd=clone):
            if (clone / 'tools/check-site.py').exists():
                output('python3', 'tools/check-site.py', cwd=clone)
            output('git', 'commit', '-qam', f'Noon {self.state["version"]}: version and checksum', cwd=clone)
            output('git', 'push', '-q', 'origin', 'HEAD:main', cwd=clone)
        return output('git', 'rev-parse', '--short', 'HEAD', cwd=clone)

    def site(self):
        self.check_final()
        with tempfile.TemporaryDirectory() as folder:
            tap = self.push_edit(folder, TAP, [('Casks/noon.rb', cask)])
            site = self.push_edit(folder, SITE, [('index.html', site_page), ('tools/homebrew-noon/Casks/noon.rb', cask)])
        for _ in range(60):
            try:
                with urllib.request.urlopen(f'{SITE_URL}?{time.time():.0f}', timeout=20) as page:
                    if self.state['final'] in page.read().decode():
                        return f'Live (site {site}, Homebrew {tap})'
            except OSError:
                pass
            time.sleep(10)
        raise Stop('the website was pushed but still shows the old version after 10 minutes')

    # In order

    def run_stage(self, stage):
        if stage in self.state['done']:
            return
        self.report(stage, 'pending', 'Running on the Mac')
        started = time.monotonic()
        try:
            said = 'Rehearsal: nothing was done' if self.rehearsal else getattr(self, stage)()
        except BaseException as error:
            why = str(error) if isinstance(error, Stop) else f'interrupted ({type(error).__name__})'
            self.report(stage, 'failure', f'Failed: {why}')
            # The page's jobs for what comes after end too, so that `resume` can rerun them.
            stages = BEFORE if stage in BEFORE else AFTER
            for later in stages[stages.index(stage) + 1:]:
                self.report(later, 'failure', f'Not run: {stage} failed')
            raise
        self.state['done'][stage] = {'said': said, 'seconds': round(time.monotonic() - started)}
        self.save()
        self.report(stage, 'success', said)

    def go(self):
        for stage in BEFORE:
            self.run_stage(stage)
        self.rerun_failed()
        self.wait_for_approval()
        for stage in AFTER:
            self.run_stage(stage)
        gates = [f'RC{self.rc} = Noon {self.state["version"]} build {self.state["build"]}, frozen {self.state["commit"][:8]}. '
                 + ('REHEARSAL: nothing was built or published.' if self.rehearsal else f'PUBLISHED {time.strftime("%B %d, %Y")}.'),
                 f'page: {self.page()}']
        gates += [f'{name}=0 ({d["seconds"]} s): {d["said"]}' for name, d in self.state['done'].items()]
        if not self.rehearsal:
            gates.append(f'ZIP SHA-256 {self.state["final"]}')
        (self.out / 'gates.txt').write_text('\n'.join(gates) + '\n')
        print('\n'.join(gates))

    def rerun_failed(self):
        """After a stage or a test failed, the page's failed jobs again (a new attempt of
        the same run, at the same commit)."""
        if not self.state.pop('failed', False):
            return
        for _ in range(360):
            run = self.workflow()
            if run['status'] == 'completed':
                if run['conclusion'] != 'success':
                    output('gh', 'run', 'rerun', str(run['id']), '-R', REPO, '--failed')
                    time.sleep(10)
                break
            time.sleep(20)
        self.save()

    def start(self, version, build, rehearsal):
        if self.state:
            raise Stop(f'RC{self.rc} was started already: use resume, or the next number')
        if not re.fullmatch(r'\d+\.\d+\.\d+', version):
            raise Stop(f'the version must look like 0.6.1, not {version}')
        output('git', 'fetch', '-q', 'origin', 'main', cwd=self.main)
        commit = output('git', 'rev-parse', 'FETCH_HEAD', cwd=self.main)

        def tracked(path):
            return output('git', 'show', f'{commit}:{path}', cwd=self.main)
        if not rehearsal:
            if output('git', 'rev-parse', 'main', cwd=self.main) != commit:
                raise Stop('the local main and origin\'s main differ')
            named = project_versions(tracked('atlas.xcodeproj/project.pbxproj'))
            if named != {(version, str(build))}:
                raise Stop(f'the Xcode project says {sorted(named)}, not {version} build {build}')
            notes = notes_for(tracked('docs/RELEASE_USER_GUIDE.md'), version)
            if subprocess.run(['gh', 'release', 'view', f'v{version}', '-R', RELEASES], capture_output=True).returncode == 0:
                raise Stop(f'v{version} is published already')
            if 'AC Power' not in output('pmset', '-g', 'batt'):
                raise Stop('plug the Mac in: a release takes about two hours')
            if '"AppleClamshellState" = Yes' in output('ioreg', '-r', '-k', 'AppleClamshellState'):
                raise Stop('open the lid: the tests stall with it closed')
            previous = max((p for p in (self.main / 'build').glob('RC*/gates.txt')
                            if 'PUBLISHED' in p.read_text()), key=lambda p: int(p.parent.name[2:]), default=None)
            if not previous or not (previous.parent / 'old-runtimes').is_dir():
                raise Stop('no published candidate in build/ to take the older runtimes from')
        source = Path.home() / 'Developer' / f'atlas-rc{self.rc}'
        if source.exists():
            raise Stop(f'{source} exists already')
        self.out.mkdir(parents=True, exist_ok=True)
        self.state = {'rc': self.rc, 'version': version, 'build': build, 'commit': commit, 'run': None,
                      'rehearsal': rehearsal, 'source': str(source), 'done': {}}
        if not rehearsal:
            (self.out / 'release-notes.md').write_text(notes)
            old = self.out / 'old-runtimes'
            last = (previous.parent / 'verify-source.txt').read_text().strip()
            shutil.copytree(previous.parent / 'old-runtimes', old, dirs_exist_ok=True)
            shutil.copy2(previous.parent / 'extract/Noon.app/Contents/MacOS/atlas-runtime',
                         old / f'{previous.parent.name.lower()}-{last[:7]}')
            self.state['old'] = len(list(old.iterdir()))
            output('git', 'worktree', 'add', '-q', '--detach', str(source), commit, cwd=self.main)
        self.save()
        self.begin_workflow()
        print(f'Noon {version} (RC{self.rc}) at {commit[:8]}: {self.page()}', flush=True)
        self.go()

    def resume(self):
        if not self.state:
            raise Stop(f'RC{self.rc} was never started')
        if not self.rehearsal and output('git', 'status', '--porcelain', cwd=self.source):
            raise Stop(f'{self.source} has changes: a release is only ever the frozen commit')
        if not self.state['run']:
            self.begin_workflow()
        self.state['failed'] = True
        self.save()
        # What is done says so again for a rerun's jobs; what failed is pending again.
        for stage in [s for s in BEFORE + AFTER if s not in self.state['done']]:
            self.report(stage, 'pending', 'Waiting its turn on the Mac')
        if all(s in self.state['done'] for s in BEFORE):
            self.rerun_failed()
        self.go()

    def show(self):
        if not self.state:
            raise Stop(f'RC{self.rc} was never started')
        print(f'Noon {self.state["version"]} build {self.state["build"]} at {self.state["commit"][:8]}\n{self.page()}')
        for stage in BEFORE + AFTER:
            done = self.state['done'].get(stage)
            print(f'  {stage:<11} {"done: " + done["said"] if done else "not yet"}')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('what', choices=['start', 'resume', 'status'])
    parser.add_argument('--rc', required=True, type=int)
    parser.add_argument('--version')
    parser.add_argument('--build', type=int)
    parser.add_argument('--rehearsal', action='store_true')
    args = parser.parse_args()
    try:
        release = Release(args.rc)
        if args.what == 'status':
            release.show()
            return 0
        lock = open(release.main / 'build' / '.release-pipeline.lock', 'w')
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise Stop('another release is running on this Mac')
        if args.what == 'start':
            if not args.version or not args.build:
                parser.error('start needs --version and --build')
            release.start(args.version, args.build, args.rehearsal)
        else:
            release.resume()
        return 0
    except Stop as why:
        print(f'release: {why}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
