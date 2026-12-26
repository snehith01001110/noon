"""What the release Mac needs, asked in seconds before a release starts: the first try of
0.7.0 failed after ten minutes because the container service was off. Each check returns
what is wrong, for the user, or None; `problems` asks them all at once."""
import re
import shutil
import subprocess
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

COMMON = Path(__file__).with_name('common.sh')
# A candidate's worktree and build folder took 27 GB for 0.7.0.
ROOM = 40


def said(*command, timeout=90, env=None):
    """(exit status, what it printed); a command that hangs or isn't there failed."""
    try:
        done = subprocess.run(command, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL, env=env)
    except (OSError, subprocess.TimeoutExpired) as why:
        return 1, str(why)
    return done.returncode, (done.stdout + done.stderr).strip()


def setting(name):
    """common.sh's default for IDENTITY or NOTARY_PROFILE: what the release's scripts use."""
    return re.search(rf'^{name}=\$\{{\w+:-([^}}]+)\}}$', COMMON.read_text(), re.M)[1]


def power():
    if 'AC Power' not in said('pmset', '-g', 'batt')[1]:
        return 'plug the Mac in: a release can take two hours'


def lid():
    if '"AppleClamshellState" = Yes' in said('ioreg', '-r', '-k', 'AppleClamshellState')[1]:
        return 'open the lid: the tests stall with it closed'


def room():
    free = shutil.disk_usage(Path.home()).free / 1e9
    if free < ROOM:
        return f'free some disk space: {free:.0f} GB left, a release takes up to {ROOM}'


def tools():
    missing = [name for name in ('cargo', 'zig', 'cargo-zigbuild', 'xcodebuild') if not shutil.which(name, path=(
        f'{Path.home()}/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin'))]
    if missing:
        return f'install {", ".join(missing)}: the build needs it'
    code, why = said('xcodebuild', '-version')  # /usr/bin has a stand-in without Xcode too
    if code != 0:
        return f'Xcode isn\'t ready: {why[-200:]}'


def containers():
    """The Linux helper is tried in a container, with the engine ssh_container_fixture.py
    takes. Apple's service is off after a restart, and is started here."""
    engine = next((name for name in ('docker', 'podman', 'container') if shutil.which(name)), None)
    if not engine:
        return 'install a container engine: the Linux helper is tried in one'
    if engine != 'container':
        return None if said(engine, 'info')[0] == 0 else f'start {engine}: the Linux helper is tried in a container'
    if said('container', 'system', 'status')[0] == 0:
        return None
    code, why = said('container', 'system', 'start', '--enable-kernel-install', timeout=180)
    if code == 0 and said('container', 'system', 'status')[0] == 0:
        print('Started Apple\'s container service (container system stop turns it off).', flush=True)
        return None
    return f'start the container service (container system start): {why[-200:]}'


def signing():
    """A real signature with the release's identity, on a copy of a small program."""
    with tempfile.TemporaryDirectory() as folder:
        shutil.copy('/usr/bin/true', f'{folder}/signed')
        code, why = said('codesign', '--force', '--timestamp', '--sign', setting('IDENTITY'), f'{folder}/signed')
    if code != 0:
        return f'signing doesn\'t work: {why[-200:]}'


def notary():
    code, why = said('xcrun', 'notarytool', 'history', '--keychain-profile', setting('NOTARY_PROFILE'))
    if code != 0:
        return f'Apple\'s notary service refuses this Mac (an agreement to accept, or the saved password): {why[-300:]}'


def update_key():
    if said('security', 'find-generic-password', '-s', 'https://sparkle-project.org', '-a', 'dev.thenoonlight.atlas')[0] != 0:
        return 'the key that signs updates isn\'t in the login keychain'


# What only tests need, and what a release needs besides.
TESTS = (power, lid, room, tools)
RELEASE = (*TESTS, containers, signing, notary, update_key)


def problems(checks):
    with ThreadPoolExecutor(max(1, len(checks))) as pool:
        return [why for why in pool.map(lambda check: check(), checks) if why]
