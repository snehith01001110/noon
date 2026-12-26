#!/usr/bin/env python3
"""A Noon release with one command, shown on one GitHub page (docs/RELEASE_PACKAGING.md,
"The pipeline"). Run on the release Mac, only on the user's word:

  scripts/release/pipeline.py prepare
  scripts/release/pipeline.py start --rc 27 --version 0.6.1 --build 12 [--rehearsal]
  scripts/release/pipeline.py resume --rc 27
  scripts/release/pipeline.py status --rc 27

`prepare` runs a release's tests on origin's `main` ahead of time, on GitHub and on this
Mac, and is no release: nothing is built to ship, signed or published. A `start` on
exactly the same files then takes those passes for its own, which leaves the build, the
approval and the publishing.

`start` freezes origin's `main` in a worktree of its own, starts the Release workflow at
that commit and runs the Mac's stages in order: the candidate, the full regression and
the soak; then, once the tests on GitHub passed and the user approved on the page,
notarization, the release and the website and Homebrew. It stops at the first failure.
`resume` goes on from the stage that failed, on the same commit; a change to the source
needs a new candidate. `--rehearsal` goes through every stage and the approval with
nothing built, signed or published; `--fail notarize` makes that stage fail the first
time, to try `resume`.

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

import ready
import tested_before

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


def main_checkout():
    """The main checkout, whichever worktree this runs from."""
    return Path(output('git', '-C', str(SCRIPTS), 'rev-parse', '--path-format=absolute', '--git-common-dir')).parent


def release_environment():
    clean = {k: v for k, v in os.environ.items()
             if not k.startswith(('GIT_TRACE2', 'ATLAS_')) and k not in ('TERM_PROGRAM', 'TERM_PROGRAM_VERSION', 'TERM_SESSION_ID')}
    # Use the same compiler as the target probe, even if Cargo has a configured override.
    clean['RUSTC'] = 'rustc'
    return clean


def check_dependencies(commit, *, mac_source=None):
    """Check the exact commit before a real release can dispatch."""
    command = [sys.executable, str(SCRIPTS.parent / 'check_advisories.py'), '--commit', commit]
    if mac_source is not None:
        command.extend(('--mac-release-source', mac_source))
    code, details = ready.said(*command, timeout=240, env=release_environment() if mac_source is not None else None)
    if code:
        raise Stop(f'dependency check for {commit[:8]} failed: {details}')
    if details:
        print(details, flush=True)


def dispatch(file, *inputs):
    """Starts a workflow at `main`; its run's number."""
    printed = output('gh', 'workflow', 'run', file, '-R', REPO, '--ref', 'main', *inputs)
    found = re.search(r'/actions/runs/(\d+)', printed)
    if not found:
        raise Stop(f'GitHub started the workflow without naming its run: {printed[:200]}')
    return int(found[1])


def api(path, *arguments):
    """GitHub's answer. Only reads and statuses come through here, so asking again is
    safe: a network that comes back within ten minutes doesn't end a release."""
    for wait in (5, 15, 30, 60, 120, 180, 190, None):
        try:
            return json.loads(output('gh', 'api', path, *arguments) or 'null')
        except Stop as why:
            if wait is None or re.search(r'HTTP 4(?!29|08)', str(why)):
                raise
            print(f'GitHub did not answer; again in {wait} s', flush=True)
            time.sleep(wait)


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


def candidate_problems(reports):
    """What the candidate's reports say is wrong. Some of the scripts only write a
    failure down, so what must be there is asked for by name."""
    problems = [f'{name}: {line.strip()}' for name, text in reports.items() for line in text.splitlines()
                if re.search(r'\bexit(?: code)? -?[1-9]|MISMATCH|^FAIL|missing$', line)]
    for name, wanted in (('inspect.txt', 'SUPublicEDKey matches the source'), ('inspect.txt', '\nidentical\n'),
                         ('package.txt', 'contents identical'), ('package.txt', 'modes and links identical'),
                         ('upgrade-probe.log', 'upgrade probe exit 0'), ('candidate-driver.log', 'notices check exit 0'),
                         ('candidate-driver.log', 'release build exit 0'), ('embedded.txt', 'embedded helper) exit 0')):
        if wanted not in reports[name]:
            problems.append(f'{name} doesn\'t say "{wanted.strip()}"')
    return problems


def approved(approvals, owner=OWNER):
    """Whether the owner approved the `release` environment. Any rejection ends the
    candidate, a later approval included."""
    ours = [a for a in approvals if any(e['name'] == ENVIRONMENT for e in a.get('environments', []))]
    if any(a['state'] == 'rejected' for a in ours):
        raise Stop('The release was rejected on GitHub: this candidate ends here.')
    return any(a['state'] == 'approved' and (a.get('user') or {}).get('login') == owner for a in ours)


class Release:
    """The Mac app's release; scripts/release/iphone.py has the iPhone app's."""
    before, after = BEFORE, AFTER
    page_file = 'release.yml'
    checks = ready.RELEASE

    def __init__(self, rc):
        self.main = main_checkout()
        self.rc = rc
        self.out = self.main / 'build' / f'RC{rc}'
        self.file = self.out / 'pipeline.json'
        self.state = json.loads(self.file.read_text()) if self.file.exists() else None

    def save(self):
        temporary = self.file.with_suffix('.tmp')
        temporary.write_text(json.dumps(self.state, indent=1) + '\n')
        temporary.replace(self.file)

    name = property(lambda self: f'RC{self.rc} = Noon')
    source = property(lambda self: Path(self.state['source']))
    rehearsal = property(lambda self: self.state['rehearsal'])
    final = property(lambda self: self.out / 'final' / 'Noon.zip')

    # GitHub

    def report(self, stage, state, description):
        # The page is public: this Mac's folders stay out of it.
        description = ' '.join(description.replace(str(Path.home()), '~').split())
        print(f'{time.strftime("%H:%M:%S")}  {stage}: {description}', flush=True)
        api(f'repos/{REPO}/statuses/{self.state["commit"]}', '-f', f'state={state}',
            '-f', f'context=release/{self.state["run"]}/{stage}', '-f', f'description={description[:140]}',
            '-f', f'target_url={self.page()}')

    def page(self):
        return f'https://github.com/{REPO}/actions/runs/{self.state["run"]}'

    def workflow(self):
        """The release's own run: the Release workflow, at the frozen commit."""
        run = api(f'repos/{REPO}/actions/runs/{self.state["run"]}')
        if run['head_sha'] != self.state['commit'] or run['path'].split('@')[0] != f'.github/workflows/{self.page_file}':
            raise Stop(f'run {self.state["run"]} is not this release’s workflow at {self.state["commit"][:8]}')
        return run

    def inputs(self):
        return '-f', f'version={self.state["version"]}', '-f', f'rc={self.rc}'

    def begin_workflow(self):
        s = self.state
        if not self.rehearsal:
            self.check_source()
            check_dependencies(s['commit'], mac_source=s['source'])
        s['run'] = dispatch(self.page_file, *self.inputs(), '-f', f'rehearsal={"true" if s["rehearsal"] else "false"}',
                            *(('-f', f'tested={s["tested"]}') if s.get('tested') else ()))
        self.save()
        try:
            self.workflow()
        except Stop:
            # `main` moved in between: that run isn't this release's.
            wrong, s['run'] = s['run'], None
            self.save()
            output('gh', 'run', 'cancel', str(wrong), '-R', REPO)
            raise

    def wait_for_approval(self):
        """Returns once the owner approved this run at this commit; kept in the state, so
        that a resume after a failed publish doesn't ask for it again. A rejection since
        then still ends the candidate."""
        given = {'run': self.state['run'], 'commit': self.state['commit']}
        if self.state.get('approved') == given:
            approved(api(f'repos/{REPO}/actions/runs/{given["run"]}/approvals'))
            return
        told = False
        while True:
            run = self.workflow()
            if approved(api(f'repos/{REPO}/actions/runs/{run["id"]}/approvals')):
                self.state['approved'] = given
                self.save()
                return
            if run['status'] == 'completed':
                raise Stop(f'The run on GitHub ended ({run["conclusion"]}) before an approval. See {self.page()}, '
                           'then resume.')
            if run['status'] == 'waiting' and not told:
                told = True
                print(f'Everything passed. Waiting for the user to approve: {self.page()}', flush=True)
            time.sleep(20)

    def rerun_failed(self, wait):
        """The page's failed jobs again: a new attempt of the same run, at the same
        commit, possible once the run has ended. With `wait`, a run that has a failed job
        is waited for; one without is left alone, waiting for its approval included."""
        while True:
            run = self.workflow()
            if run['status'] == 'completed':
                if run['conclusion'] != 'success':
                    output('gh', 'run', 'rerun', str(run['id']), '-R', REPO, '--failed')
                    for _ in range(30):
                        if self.workflow()['status'] != 'completed':
                            break
                        time.sleep(5)
                return
            jobs = api(f'repos/{REPO}/actions/runs/{run["id"]}/jobs?per_page=100')['jobs']
            if not wait or not any(job['conclusion'] in ('failure', 'cancelled', 'timed_out') for job in jobs):
                return
            time.sleep(20)

    # The Mac's stages. Each raises Stop when it fails and returns what the page says.

    def run_script(self, log, *command, env=None):
        """A command with a release run's environment: awake, and without this
        terminal's or Noon's own variables."""
        clean = release_environment()
        clean.update(env or {})
        with open(self.out / log, 'w') as file:
            code = subprocess.run(['caffeinate', '-i', *map(str, command)], cwd=self.source, env=clean,
                                  stdout=file, stderr=subprocess.STDOUT).returncode
        if code != 0:
            raise Stop(f'exit {code}; see build/{self.out.name}/{log}')

    def script(self, name, log, env=None):
        self.run_script(log, self.source / 'scripts/release' / name, '--rc', self.rc, '--source', self.source,
                        '--out', self.out, env=env)

    def candidate(self):
        self.script('candidate.sh', 'candidate-driver.log')
        names = ('candidate-driver.log', 'inspect.txt', 'package.txt', 'upgrade-probe.log', 'embedded.txt')
        problems = candidate_problems({name: (self.out / name).read_text() for name in names})
        if problems:
            raise Stop('; '.join(problems))
        zips = list(self.out.glob('Noon-*-signed-*.zip'))
        if len(zips) != 1:
            raise Stop(f'expected one signed ZIP in build/RC{self.rc}, found {len(zips)}')
        self.state['signed'] = {'name': zips[0].name, 'sha256': sha256(zips[0])}
        return f'Built, signed and inspected; opens {self.state["old"]} older versions\' data'

    def regression(self):
        self.script('verify-run.sh', 'verify-driver.log', env={'ATLAS_SUITE_JOBS': '4'})
        return (self.out / 'verify-result.txt').read_text().strip().split(' at ')[0]

    def wait_for_quiet(self, minutes=30):
        """The soak measures speed: beside other agents' builds it fails for nothing (0.7.0's
        first one, with a load of 28 at its start and 93 at its worst on 18 cores)."""
        cores, told = os.cpu_count(), False
        for _ in range(minutes * 2):
            load = os.getloadavg()[0]
            if load < cores:
                return
            if not told:
                told = True
                print(f'The soak waits for a quieter Mac (load {load:.0f} on {cores} cores)', flush=True)
            time.sleep(30)
        raise Stop(f'the Mac stayed too busy to measure for {minutes} minutes (load {load:.0f} on {cores} cores): '
                   'let the other builds finish, then go on')

    def soak_runs(self):
        folder = self.source / 'build/Soak'
        return set(folder.iterdir()) if folder.is_dir() else set()

    def why_soak_failed(self, earlier):
        """What the failed soak's own report says, and the Mac's load if that may be why.
        A run that wrote no report, or half of one, adds nothing to the reason there is."""
        try:
            last = max(self.soak_runs() - earlier, key=lambda run: run.name)
            report = json.loads((last / 'report.json').read_text())
            found, load, cores = report.get('failures') or [], report.get('load_max') or 0, os.cpu_count()
            said = f'; {found[0]}' if found else ''
            return said + (f'; the load reached {load:.0f} on {cores} cores, which may be why' if load > 2 * cores else '')
        except Exception:  # never in the way of the failure itself
            return ''

    def soak(self):
        """Reused, as the regression is, from a pass on the same files with the same tools."""
        said = 'The runtime held up under load for 15 minutes'
        tree = output('git', 'rev-parse', 'HEAD^{tree}', cwd=self.source)
        tools = output('bash', str(self.source / 'scripts/verify_fingerprint.sh'))
        kept = self.main / 'build/soak-passed' / tree
        try:
            record = json.loads((kept / 'record.json').read_text())
        except (OSError, ValueError):
            record = {}
        if record.get('tools') == tools and (kept / 'soak').is_dir():
            shutil.copytree(kept / 'soak', self.out / 'soak', dirs_exist_ok=True)
            return f'{said} (on {record["passed"]}, the same files and tools)'
        self.wait_for_quiet()
        earlier = self.soak_runs()
        try:
            self.run_script('soak.log', self.source / 'scripts/verify.sh', 'soak')
        except Stop as why:
            raise Stop(f'{why}{self.why_soak_failed(earlier)}')
        shutil.copytree(self.source / 'build/Soak', self.out / 'soak', dirs_exist_ok=True)
        self.check_source()
        try:
            # This run's own report; the record goes last, so a copy cut short is no pass.
            shutil.rmtree(kept, ignore_errors=True)
            passed = max((self.source / 'build/Soak').iterdir(), key=lambda run: run.name)
            shutil.copytree(passed, kept / 'soak' / passed.name)
            (kept / 'record.json').write_text(json.dumps(
                {'passed': time.strftime('%Y-%m-%d %H:%M'), 'commit': self.state['commit'], 'tools': tools}, indent=1) + '\n')
        except OSError as why:
            print(f'The soak passed, but isn\'t kept for another release: {why}', flush=True)
        return said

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

    def published(self, tag):
        """None, "draft" or "published". An unanswered question is never "no release"."""
        asked = subprocess.run(['gh', 'release', 'view', tag, '-R', RELEASES, '--json', 'isDraft', '--jq', '.isDraft'],
                               capture_output=True, text=True)
        if asked.returncode == 0:
            return 'draft' if asked.stdout.strip() == 'true' else 'published'
        if 'release not found' in asked.stderr:
            return None
        raise Stop(f'GitHub did not say whether {tag} exists: {asked.stderr.strip()[-200:]}')

    def make_appcast(self, appcast, notes):
        """Signed once for this ZIP and kept: a second one would differ from the published."""
        if appcast.exists() and self.state.get('appcast') == sha256(appcast):
            return
        self.report('publish', 'pending', 'Signing the update (macOS may ask on the Mac)')
        self.run_script('appcast.log', self.source / 'scripts/make-appcast.sh', '--zip', self.final,
                        '--version', self.state['version'], '--notes', notes, '--sparkle-bin',
                        self.out / 'Release/SourcePackages/artifacts/sparkle/Sparkle/bin')
        self.state['appcast'] = sha256(appcast)
        self.save()

    def publish(self):
        digest, tag = self.check_final(), f'v{self.state["version"]}'
        notes, appcast = self.out / 'release-notes.md', self.final.parent / 'appcast.xml'
        there = self.published(tag)
        if there == 'published' and not self.state.get('appcast'):
            raise Stop(f'{tag} was already published by something else')
        if there != 'published':
            self.make_appcast(appcast, notes)
            body = self.out / 'release-body.md'
            body.write_text(f'{notes.read_text()}\n---\n\nApple silicon. `Noon.zip` SHA-256: `{digest}`\n')
            # A draft until both files are up, so an interrupted upload is never public.
            if there is None:
                output('gh', 'release', 'create', tag, '-R', RELEASES, '--draft', '--title',
                       f'Noon {self.state["version"]}', '--notes-file', str(body))
            output('gh', 'release', 'upload', tag, str(self.final), str(appcast), '-R', RELEASES, '--clobber')
            output('gh', 'release', 'edit', tag, '-R', RELEASES, '--draft=false', '--latest')
        # Whether made now or before an interruption: what anyone downloads is what was approved.
        with tempfile.TemporaryDirectory() as folder:
            for attempt in range(12):
                try:
                    for name in ('appcast.xml', 'Noon.zip'):
                        output('curl', '-sfL', '-o', f'{folder}/{name}',
                               f'https://github.com/{RELEASES}/releases/latest/download/{name}')
                    if sha256(f'{folder}/Noon.zip') == digest and sha256(f'{folder}/appcast.xml') == self.state['appcast']:
                        break
                except Stop:
                    pass
                time.sleep(10)
            else:
                raise Stop(f'{tag} is out, but the latest download is not it')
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
                output('python3', '-I', 'tools/check-site.py', cwd=clone)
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

    def check_source(self):
        """What is built, tested and published is the commit the page names and the user
        approves, asked before every stage."""
        head = output('git', 'rev-parse', 'HEAD', cwd=self.source)
        if head != self.state['commit'] or output('git', 'status', '--porcelain', cwd=self.source):
            raise Stop(f'{self.source} is not the frozen commit {self.state["commit"][:8]}, unchanged: '
                       'a change needs a new candidate')

    def rehearse(self, stage):
        if self.state.get('fail') == stage:
            self.state['fail'] = None
            self.save()
            raise Stop('Rehearsal: this failure is on purpose')
        return 'Rehearsal: nothing was done'

    def run_stage(self, stage):
        if stage in self.state['done']:
            return
        self.report(stage, 'pending', 'Running on the Mac')
        started = time.monotonic()
        try:
            if self.rehearsal:
                said = self.rehearse(stage)
            else:
                self.check_source()
                said = getattr(self, stage)()
                self.check_source()
        except BaseException as error:
            why = str(error) if isinstance(error, Stop) else f'interrupted ({type(error).__name__})'
            try:
                self.report(stage, 'failure', f'Failed: {why}')
                # The page's jobs for what comes after end too, so that `resume` can rerun them.
                stages = self.before if stage in self.before else self.after
                for later in stages[stages.index(stage) + 1:]:
                    self.report(later, 'failure', f'Not run: {stage} failed')
            except Stop as unsent:
                print(f'(the page was not told: {unsent})', file=sys.stderr)
            raise
        self.state['done'][stage] = {'said': said, 'seconds': round(time.monotonic() - started)}
        self.save()
        self.report(stage, 'success', said)

    def go(self, resumed=False):
        for stage in self.before:
            self.run_stage(stage)
        if resumed and not self.state.get('approved'):
            self.rerun_failed(wait=True)
        self.wait_for_approval()
        for stage in self.after:
            self.run_stage(stage)
        if resumed:  # so that the page ends green
            self.rerun_failed(wait=True)
        gates = [f'{self.name} {self.state["version"]} build {self.state["build"]}, frozen {self.state["commit"][:8]}. '
                 + ('REHEARSAL: nothing was built or published.' if self.rehearsal else f'PUBLISHED {time.strftime("%B %d, %Y")}.'),
                 f'page: {self.page()}']
        gates += [f'{name}=0 ({d["seconds"]} s): {d["said"]}' for name, d in self.state['done'].items()]
        if not self.rehearsal and self.state.get('final'):
            gates.append(f'ZIP SHA-256 {self.state["final"]}')
        (self.out / 'gates.txt').write_text('\n'.join(gates) + '\n')
        print('\n'.join(gates))

    def check_ready(self, built=False):
        """Everything this Mac lacks, said at once and before anything starts. Once the
        candidate is built, its room is taken already."""
        wrong = ready.problems([check for check in self.checks if not built or check is not ready.room])
        if wrong:
            raise Stop('not started. ' + '; '.join(wrong))

    def latest_main(self):
        output('git', 'fetch', '-q', 'origin', 'main', cwd=self.main)
        return output('git', 'rev-parse', 'FETCH_HEAD', cwd=self.main)

    def releasable(self, commit):
        """The version, build and notes `commit` would be released as."""
        def tracked(path):
            return output('git', 'show', f'{commit}:{path}', cwd=self.main)
        if output('git', 'rev-parse', 'main', cwd=self.main) != commit:
            raise Stop('the local main and origin\'s main differ')
        named = project_versions(tracked('atlas.xcodeproj/project.pbxproj'))
        if len(named) != 1:
            raise Stop(f'the Xcode project names more than one version: {sorted(named)}')
        version, build = next(iter(named))
        notes = notes_for(tracked('docs/RELEASE_USER_GUIDE.md'), version)
        if self.published(f'v{version}'):
            raise Stop(f'v{version} exists already: main needs the next version, build and notes')
        return version, build, notes

    def tested(self, commit):
        """A run on GitHub that passed a release's tests on exactly `commit`'s files, or None.
        The page's own job asks again (tested_before.py)."""
        def tree(sha):
            try:
                return output('git', 'rev-parse', '--verify', '-q', f'{sha}^{{tree}}', cwd=self.main)
            except Stop:
                return None  # a commit this Mac never had
        wanted = tree(commit)
        for run in api(f'repos/{REPO}/actions/runs?event=workflow_dispatch&status=success&per_page=100')['workflow_runs']:
            if tested_before.refusal(run, tree(run['head_sha']), wanted, REPO, lambda: api(
                    f'repos/{REPO}/actions/runs/{run["id"]}/jobs?per_page=100')['jobs']) is None:
                print(f'GitHub\'s tests passed on these very files already: {run["html_url"]}', flush=True)
                return run['id']

    def start(self, version, build, rehearsal, fail):
        if self.state:
            raise Stop(f'RC{self.rc} was started already: use resume, or the next number')
        if not re.fullmatch(r'\d+\.\d+\.\d+', version):
            raise Stop(f'the version must look like 0.6.1, not {version}')
        commit = self.latest_main()
        if not rehearsal:
            *named, notes = self.releasable(commit)
            if named != [version, str(build)]:
                raise Stop(f'the Xcode project says {" build ".join(named)}, not {version} build {build}')
            self.check_ready()
            previous = max((p for p in (self.main / 'build').glob('RC*/gates.txt')
                            if 'PUBLISHED' in p.read_text()), key=lambda p: int(p.parent.name[2:]), default=None)
            if not previous or not (previous.parent / 'old-runtimes').is_dir():
                raise Stop('no published candidate in build/ to take the older runtimes from')
        source = Path.home() / 'Developer' / f'atlas-rc{self.rc}'
        if source.exists():
            raise Stop(f'{source} exists already')
        self.out.mkdir(parents=True, exist_ok=True)
        self.state = {'rc': self.rc, 'version': version, 'build': build, 'commit': commit, 'run': None,
                      'tested': self.tested(commit), 'rehearsal': rehearsal, 'fail': fail, 'source': str(source), 'done': {}}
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
            raise Stop(f'{self.out.name} was never started')
        if not self.rehearsal and any(stage not in self.state['done'] for stage in self.before):
            self.check_ready(built=self.before[0] in self.state['done'])
        if self.state['run']:
            self.workflow()
        else:
            self.begin_workflow()
        # The page's jobs read the newest status: what is done says so again (its report may
        # not have arrived), and what failed is pending again.
        for stage in self.before + self.after:
            done = self.state['done'].get(stage)
            self.report(stage, 'success' if done else 'pending', done['said'] if done else 'Waiting its turn on the Mac')
        self.rerun_failed(wait=False)
        self.go(resumed=True)

    def show(self):
        if not self.state:
            raise Stop(f'{self.out.name} was never started')
        print(f'{self.name} {self.state["version"]} build {self.state["build"]} at {self.state["commit"][:8]}\n{self.page()}')
        for stage in self.before + self.after:
            done = self.state['done'].get(stage)
            print(f'  {stage:<11} {"done: " + done["said"] if done else "not yet"}')


class Prepared(Release):
    """`prepare`: a release's tests on `main`, before one is asked for. What passes is kept
    where a release looks for it: build/verify-passed, build/soak-passed and GitHub's runs."""
    checks = ready.TESTS

    def __init__(self):
        self.main, self.rc, self.state = main_checkout(), 'prepare', None
        self.out = self.main / 'build/Prepare'

    def on_github(self, commit):
        """The run that tests `commit`: one that passed, one under way, or a new one."""
        there = self.tested(commit)
        if there:
            return there
        for run in api(f'repos/{REPO}/actions/workflows/runtime.yml/runs?head_sha={commit}&per_page=20')['workflow_runs']:
            if run['status'] != 'completed':
                return run['id']
        run = dispatch('runtime.yml')
        if api(f'repos/{REPO}/actions/runs/{run}')['head_sha'] != commit:
            output('gh', 'run', 'cancel', str(run), '-R', REPO)
            raise Stop('main moved in between: prepare again')
        return run

    def finished(self, run):
        while True:
            now = api(f'repos/{REPO}/actions/runs/{run}')
            if now['status'] == 'completed':
                if now['conclusion'] != 'success':
                    raise Stop(f'{now["conclusion"]}, see {now["html_url"]}')
                return now['html_url']
            time.sleep(60)

    def drop(self, source):
        """Removes the tests' folder. Git keeps one with changed files; a commit made there
        that nothing else holds is somebody's work too."""
        if not output('git', 'for-each-ref', '--count=1', '--contains', 'HEAD', cwd=source):
            raise Stop(f'{source} has commits that are on no branch: put them on one first')
        output('git', 'worktree', 'remove', str(source), cwd=self.main)

    def prepare(self):
        commit = self.latest_main()
        version, build, _ = self.releasable(commit)
        self.check_ready()
        for later in ready.problems([check for check in ready.RELEASE if check not in self.checks]):
            print(f'Before the release: {later}', flush=True)
        source = Path.home() / 'Developer/atlas-prepare'
        if source.exists():  # an earlier one that failed
            self.drop(source)
        self.out.mkdir(parents=True, exist_ok=True)
        output('git', 'worktree', 'add', '-q', '--detach', str(source), commit, cwd=self.main)
        self.state = {'commit': commit, 'source': str(source)}
        print(f'Testing Noon {version} build {build} at {commit[:8]}, about 75 minutes; logs in build/Prepare', flush=True)
        run, failed = self.on_github(commit), []
        # Each is run whatever the others say: one go names everything there is to fix.
        for name, test in (('regression', self.regression), ('soak', self.soak), ('GitHub', lambda: self.finished(run))):
            try:
                if name != 'GitHub':
                    self.check_source()
                print(f'{time.strftime("%H:%M:%S")}  {name}: {test()}', flush=True)
            except Exception as why:
                failed.append(f'{name}: {why}')
                print(f'{time.strftime("%H:%M:%S")}  {name}: Failed: {why}', flush=True)
        if failed:
            raise Stop(f'{len(failed)} of 3 failed at {commit[:8]} (kept in {source}): ' + '; '.join(failed))
        self.drop(source)
        print(f'Everything passed at {commit[:8]}: a release of these files only builds, asks and publishes.')
        if self.latest_main() != commit:
            print('main has moved since: a release of it runs its tests again.')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('what', choices=['prepare', 'start', 'resume', 'status'])
    parser.add_argument('--rc', type=int)
    parser.add_argument('--version')
    parser.add_argument('--build', type=int)
    parser.add_argument('--rehearsal', action='store_true')
    parser.add_argument('--fail', choices=BEFORE + AFTER, help='a rehearsal\'s stage that fails the first time')
    args = parser.parse_args()
    if args.fail and not args.rehearsal:
        parser.error('--fail is for a rehearsal')
    if args.what == 'prepare':
        return run(Prepared, 'start', lambda release: release.prepare())
    if args.rc is None:
        parser.error(f'{args.what} needs --rc')

    def start(release):
        if not args.version or not args.build:
            parser.error('start needs --version and --build')
        release.start(args.version, args.build, args.rehearsal, args.fail)
    return run(lambda: Release(args.rc), args.what, start)


def run(make, what, start):
    """One release at a time on this Mac, either app's."""
    try:
        release = make()
        if what == 'status':
            release.show()
            return 0
        lock = open(release.main / 'build' / '.release-pipeline.lock', 'w')
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise Stop('another release, or a prepare, is running on this Mac')
        if what == 'start':
            start(release)
        else:
            release.resume()
        return 0
    except Stop as why:
        print(f'release: {why}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main())
