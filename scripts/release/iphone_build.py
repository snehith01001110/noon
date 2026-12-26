#!/usr/bin/env python3
"""The iPhone app's build and its upload to App Store Connect, on GitHub's Macs (iphone.yml;
docs/RELEASE_PACKAGING.md, "The iPhone app's release").

  iphone_build.py archive VERSION BUILD           → build/iphone/Noon.xcarchive.tar, unsigned
  iphone_build.py upload VERSION BUILD DIGEST [--rehearsal]

`archive` has no key at hand. `upload` runs on another machine, once the user approved: it
takes that very archive (DIGEST), signs it, looks at what Apple would get and sends it. Its
keys are the `release` environment's secrets (iphone_keys.py puts them there).
`--rehearsal` stops before sending, after Apple's own check of the package."""
import base64
import hashlib
import os
import plistlib
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / 'build/iphone'
PROJECT = 'noon-phone/NoonPhone.xcodeproj'
BUNDLE = 'dev.thenoonlight.noon'
TEAM = '68YAY3V65J'
# Where the app keeps the key to its notifications, for both extensions to read: without it
# a live card can't say who needs you (PhonePushKey).
GROUP = 'group.dev.thenoonlight.noon'
# Each part of the app: its folder, bundle ID, entitlements file and profile's secret.
# The extensions first: a signature seals what is inside it.
PARTS = (('PlugIns/NoonCard.appex', f'{BUNDLE}.card', 'NoonExtension', 'IPHONE_PROFILE_CARD'),
         ('PlugIns/NoonAlerts.appex', f'{BUNDLE}.alerts', 'NoonExtension', 'IPHONE_PROFILE_ALERTS'),
         ('.', BUNDLE, 'NoonPhone', 'IPHONE_PROFILE_APP'))
# The rest of the secrets: the certificate with its key, and what the upload signs in with.
SECRETS = ('IPHONE_CERTIFICATE', 'IPHONE_CERTIFICATE_PASSWORD', 'APPLE_API_KEY', 'APPLE_API_KEY_ID', 'APPLE_API_ISSUER')
# Private calls that iroh's sockets make when built for speed: the App Store refuses them.
PRIVATE = (b'sendmsg_x', b'recvmsg_x')
# What Apple wants a reason for in PrivacyInfo.xcprivacy: the symbols and Objective-C methods
# of its list (NSPrivacyAccessedAPIType), and the categories of which one must be declared.
ATTRIBUTES = 'getattrlist fgetattrlist getattrlistat'
REASONS = (
    (('FileTimestamp',), 'stat fstat fstatat lstat getattrlistbulk NSFileCreationDate NSFileModificationDate '
     'NSURLContentModificationDateKey NSURLCreationDateKey fileModificationDate'),
    (('FileTimestamp', 'DiskSpace'), ATTRIBUTES),
    (('SystemBootTime',), 'mach_absolute_time systemUptime'),
    (('DiskSpace',), 'statfs statvfs fstatfs fstatvfs NSFileSystemFreeSize NSFileSystemSize '
     'NSURLVolumeAvailableCapacityKey NSURLVolumeAvailableCapacityForImportantUsageKey '
     'NSURLVolumeAvailableCapacityForOpportunisticUsageKey NSURLVolumeTotalCapacityKey'),
    (('ActiveKeyboards',), 'activeInputModes'),
    (('UserDefaults',), 'NSUserDefaults'))
# Apple's refusals of a build number it already has.
TAKEN = re.compile(r'previously uploaded|already been (?:used|uploaded)|redundant binary', re.I)


class Stop(Exception):
    """It can't go on; the message says why."""


def run(*command, quiet=False, **options):
    """What it printed. Its words end up on a public page: no key is ever an argument."""
    done = subprocess.run([str(part) for part in command], cwd=ROOT, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, errors='replace', **options)
    if not quiet or done.returncode:
        print(done.stdout[-6000:], flush=True)
    if done.returncode:
        raise Stop(f'{Path(str(command[0])).name} {command[1]} failed (exit {done.returncode})')
    return done.stdout


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


# What can be judged without Apple or a build (scripts/test_release_pipeline.py).

def app_problems(info, version, build, bundle=BUNDLE):
    wanted = {'CFBundleIdentifier': bundle, 'CFBundleShortVersionString': version, 'CFBundleVersion': str(build)}
    return [f'{key} is {info.get(key)}, not {value}' for key, value in wanted.items() if info.get(key) != value]


def store_problems(info, bundle=BUNDLE):
    """The App Store's answers in an Info.plist. iPad support can never be taken back."""
    problems = [] if info.get('UIDeviceFamily') == [1] else [f'{bundle} is for {info.get("UIDeviceFamily")}, not the iPhone alone']
    if bundle == BUNDLE and info.get('ITSAppUsesNonExemptEncryption') is not False:
        problems.append('ITSAppUsesNonExemptEncryption isn\'t NO')
    return problems


def call_problems(name, binary, calls, privacy):
    """What Apple would refuse in a program: its bytes, the names it calls, its bundle's manifest."""
    problems = [f'{name} names the private call {call.decode()}' for call in PRIVATE if call in binary]
    declared = {entry.get('NSPrivacyAccessedAPIType', '').removeprefix('NSPrivacyAccessedAPICategory')
                for entry in privacy.get('NSPrivacyAccessedAPITypes', []) if entry.get('NSPrivacyAccessedAPITypeReasons')}
    for categories, listed in REASONS:
        if declared.isdisjoint(categories) and (used := sorted(calls.intersection(listed.split()))):
            problems.append(f'{name} uses {", ".join(used)}, but its PrivacyInfo.xcprivacy gives no reason for {" or ".join(categories)}')
    return problems


def called(symbols, methods):
    """The names in `nm -u -j`'s and `otool -v -s __TEXT __objc_methname`'s words."""
    names = ({line.strip().removeprefix('_') for line in symbols.splitlines()}
             | {line.split()[-1] for line in methods.splitlines() if line.strip()})
    # The class, or SwiftUI's @AppStorage, which reaches it without naming the class.
    settings = any('NSUserDefaults' in name or '7SwiftUI10AppStorageV' in name for name in names)
    return names | ({'NSUserDefaults'} if settings else set())


def group_problems(rights, name):
    return [] if GROUP in rights.get('com.apple.security.application-groups', []) else [f'{name} isn\'t in {GROUP}']


def rights_for(name, bundle):
    """The entitlements file as Xcode would sign it."""
    text = (ROOT / f'noon-phone/{name}.entitlements').read_text().replace('$(AppIdentifierPrefix)', f'{TEAM}.')
    return {**plistlib.loads(text.encode()), 'application-identifier': f'{TEAM}.{bundle}',
            'com.apple.developer.team-identifier': TEAM}


def signed_problems(rights, name, bundle):
    """What a signed part may do, against what its own file asks for."""
    problems = group_problems(rights, bundle)
    if rights.get('get-task-allow'):
        problems.append(f'{bundle} can be debugged: signed for development')
    for key, wanted in rights_for(name, bundle).items():
        wanted = 'production' if key == 'aps-environment' else wanted
        if rights.get(key) != wanted:
            problems.append(f'{bundle}: {key} is {rights.get(key)}, not {wanted}')
    return problems


def profile_problems(profile, bundle, certificate=None, now=None):
    """Why this App Store profile (its plist) can't sign `bundle` with `certificate` (DER)."""
    rights, problems = profile.get('Entitlements', {}), []
    if rights.get('application-identifier') != f'{TEAM}.{bundle}':
        problems.append(f'is for {rights.get("application-identifier")}, not {TEAM}.{bundle}')
    if profile.get('IsXcodeManaged'):
        problems.append('is managed by Xcode: make one by hand')
    if 'ProvisionedDevices' in profile or rights.get('get-task-allow') or profile.get('ProvisionsAllDevices'):
        problems.append('isn\'t an App Store Connect profile')
    if GROUP not in rights.get('com.apple.security.application-groups', []):
        problems.append(f'doesn\'t have the App Group {GROUP}')
    if bundle == BUNDLE and rights.get('aps-environment') != 'production':
        problems.append('doesn\'t have Push Notifications')
    if certificate is not None and certificate not in profile.get('DeveloperCertificates', []):
        problems.append('is for another certificate')
    expires = profile.get('ExpirationDate')
    now = now or datetime.now(timezone.utc).replace(tzinfo=None)
    if not expires or expires < now + timedelta(days=1):
        problems.append(f'expired or is about to ({expires})')
    return problems


def read_profile(path):
    done = subprocess.run(['security', 'cms', '-D', '-i', str(path)], capture_output=True)
    if done.returncode:
        raise Stop(f'{Path(path).name} is not a provisioning profile')
    return plistlib.loads(done.stdout)


def inspect(app):
    """Every program in the app, against the App Store's rules."""
    problems = []
    for folder, bundle, _, _ in PARTS:
        problems += store_problems(plistlib.loads((app / folder / 'Info.plist').read_bytes()), bundle)
    programs = 0
    for file in sorted(path for path in app.rglob('*') if path.is_file() and not path.is_symlink()):
        binary = file.read_bytes()
        if binary[:4] not in (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe'):
            continue
        programs += 1
        # Apple reads the manifest of the bundle a program is in; the app's doesn't speak for the others.
        privacy = file.parent / 'PrivacyInfo.xcprivacy'
        calls = called(run('xcrun', 'nm', '-u', '-j', file, quiet=True),
                       run('xcrun', 'otool', '-X', '-v', '-s', '__TEXT', '__objc_methname', file, quiet=True))
        problems += call_problems(str(file.relative_to(app)), binary, calls,
                                  plistlib.loads(privacy.read_bytes()) if privacy.exists() else {})
    if programs < len(PARTS):
        problems.append(f'only {programs} programs to look at, not {len(PARTS)}')
    return problems


# The two jobs

def archive(version, build):
    shutil.rmtree(OUT, ignore_errors=True)
    OUT.mkdir(parents=True)
    # The notices are both apps', read from what cargo has here.
    for crates in ('Runtime', 'noon-phone/link'):
        run('cargo', 'fetch', '--locked', '--manifest-path', f'{crates}/Cargo.toml', quiet=True)
    run('python3', 'scripts/generate-notices.py', '--check')
    run('bash', 'scripts/build-noon-link-xcframework.sh')
    run('xcodebuild', '-quiet', '-project', PROJECT, '-scheme', 'NoonPhone', '-configuration', 'Release',
        '-destination', 'generic/platform=iOS', '-derivedDataPath', OUT / 'DerivedData',
        '-archivePath', OUT / 'Noon.xcarchive', 'CODE_SIGNING_ALLOWED=NO', 'archive')
    problems = []
    for folder, bundle, _, _ in PARTS:
        info = OUT / 'Noon.xcarchive/Products/Applications/Noon.app' / folder / 'Info.plist'
        problems += app_problems(plistlib.loads(info.read_bytes()), version, build, bundle)
    # Here too, so that a refusal comes before the user is asked to approve.
    problems += inspect(OUT / 'Noon.xcarchive/Products/Applications/Noon.app')
    if problems:
        raise Stop('; '.join(problems))
    packed = OUT / 'Noon.xcarchive.tar'
    run('tar', '-cf', packed, '-C', OUT, 'Noon.xcarchive')
    digest = sha256(packed)
    print(f'Noon for iPhone {version} ({build}), not signed: {digest}')
    if 'GITHUB_OUTPUT' in os.environ:
        with open(os.environ['GITHUB_OUTPUT'], 'a') as told:
            told.write(f'digest={digest}\n')


def upload(version, build, digest, rehearsal):
    packed = OUT / 'Noon.xcarchive.tar'
    if sha256(packed) != digest:
        raise Stop('the archive is not the one that was built and approved')
    wanted = [*SECRETS, *(part[3] for part in PARTS)]
    # Out of the environment at once: no program started here inherits them.
    keys = {name: os.environ.pop(name, '') for name in wanted}
    if missing := [name for name, value in keys.items() if not value]:
        raise Stop(f'the release environment lacks {", ".join(missing)}: scripts/release/iphone_keys.py puts them there')
    private = Path(tempfile.mkdtemp(prefix='noon-keys-'))
    private.chmod(0o700)
    keychain = private / 'noon.keychain-db'
    before = [line.strip().strip('"') for line in run('security', 'list-keychains', '-d', 'user', quiet=True).splitlines()]
    try:
        package = sign(packed, version, build, keys, private, keychain, before)
        send(package, version, build, keys, private, rehearsal)
    finally:
        subprocess.run(['security', 'list-keychains', '-d', 'user', '-s', *before], capture_output=True)
        subprocess.run(['security', 'delete-keychain', str(keychain)], capture_output=True)
        shutil.rmtree(private, ignore_errors=True)


def sign(packed, version, build, keys, private, keychain, before):
    """The package for the App Store, looked at after Xcode signed it."""
    certificate = private / 'certificate.p12'
    certificate.write_bytes(base64.b64decode(keys['IPHONE_CERTIFICATE']))
    # A password for a keychain that lasts this one job, on a machine that does too.
    lock = secrets.token_hex(16)
    for command in (['create-keychain', '-p', lock, keychain], ['set-keychain-settings', '-lut', '3600', keychain],
                    ['unlock-keychain', '-p', lock, keychain],
                    ['import', certificate, '-k', keychain, '-f', 'pkcs12', '-P', keys['IPHONE_CERTIFICATE_PASSWORD'],
                     '-T', '/usr/bin/codesign'],
                    ['set-key-partition-list', '-S', 'apple-tool:,apple:', '-s', '-k', lock, keychain],
                    ['list-keychains', '-d', 'user', '-s', keychain, *before]):
        if subprocess.run(['security', *map(str, command)], capture_output=True).returncode:
            raise Stop(f'the certificate could not be put in a keychain (security {command[0]})')
    der = subprocess.run(['security', 'find-certificate', '-c', 'Apple Distribution', '-p', str(keychain)],
                         capture_output=True, text=True).stdout
    if 'BEGIN CERTIFICATE' not in der:
        raise Stop('IPHONE_CERTIFICATE has no Apple Distribution certificate')
    der = base64.b64decode(''.join(line for line in der.splitlines() if '-----' not in line))
    folder = Path.home() / 'Library/Developer/Xcode/UserData/Provisioning Profiles'
    folder.mkdir(parents=True, exist_ok=True)
    profiles, problems = {}, []
    for _, bundle, _, secret in PARTS:
        file = private / f'{secret}.mobileprovision'
        file.write_bytes(base64.b64decode(keys[secret]))
        profile = read_profile(file)
        problems += [f'the profile for {bundle} {why}' for why in profile_problems(profile, bundle, der)]
        profiles[bundle] = profile['UUID']
        shutil.copy2(file, folder / f'{profile["UUID"]}.mobileprovision')
    if problems:
        raise Stop('; '.join(problems))

    run('tar', '-xf', packed, '-C', OUT)
    app = OUT / 'Noon.xcarchive/Products/Applications/Noon.app'
    # Xcode's export keeps the rights it finds in a signature, and an unsigned app has none.
    for part, bundle, name, _ in PARTS:
        rights = private / f'{bundle}.plist'
        rights.write_bytes(plistlib.dumps(rights_for(name, bundle)))
        run('codesign', '-f', '-s', '-', '--generate-entitlement-der', '--entitlements', rights, app / part)
    options = private / 'export.plist'
    options.write_bytes(plistlib.dumps({
        'method': 'app-store-connect', 'destination': 'export', 'teamID': TEAM, 'signingStyle': 'manual',
        'signingCertificate': 'Apple Distribution', 'provisioningProfiles': profiles,
        'manageAppVersionAndBuildNumber': False, 'uploadSymbols': True}))
    run('xcodebuild', '-exportArchive', '-archivePath', OUT / 'Noon.xcarchive', '-exportOptionsPlist', options,
        '-exportPath', OUT / 'export')
    package = OUT / 'export/Noon.ipa'
    look(package, version, build)
    return package


def look(package, version, build):
    """What Apple would get: the version, the signature, what each part may do and what it calls."""
    inside = OUT / 'package'
    run('ditto', '-x', '-k', package, inside)
    app = inside / 'Payload/Noon.app'
    run('codesign', '--verify', '--strict', '--deep', app)
    problems = inspect(app)
    for part, bundle, name, _ in PARTS:
        problems += app_problems(plistlib.loads((app / part / 'Info.plist').read_bytes()), version, build, bundle)
        rights = subprocess.run(['codesign', '-d', '--entitlements', '-', '--xml', str(app / part)], capture_output=True).stdout
        problems += signed_problems(plistlib.loads(rights), name, bundle)
        if f'TeamIdentifier={TEAM}' not in run('codesign', '-dvv', app / part, quiet=True):
            problems.append(f'{bundle} is not signed by {TEAM}')
    if problems:
        raise Stop('; '.join(problems))
    print(f'Signed {version} ({build}): {sha256(package)}', flush=True)


def send(package, version, build, keys, private, rehearsal):
    key = private / 'AuthKey.p8'
    key.write_text(keys['APPLE_API_KEY'])
    access = ['--api-key', keys['APPLE_API_KEY_ID'], '--api-issuer', keys['APPLE_API_ISSUER'], '--p8-file-path', key]
    for what in ('--validate-app', *(() if rehearsal else ('--upload-package',))):
        # altool can print an error and exit 0, and a warning beside a success: only this counts.
        done = subprocess.run(['xcrun', 'altool', what, str(package), *map(str, access)], stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, text=True, errors='replace')
        print(done.stdout[-6000:], flush=True)
        if TAKEN.search(done.stdout):
            raise Stop(f'Apple has a build {build} already. If an earlier attempt here was cut off while uploading, '
                       'that is this one: look in TestFlight. Otherwise raise the build number')
        if done.returncode or not re.search(r'\b(?:SUCCEEDED with|(?:Upload|Verify) succeeded\.|No errors (?:uploading|validating))', done.stdout):
            raise Stop(f'altool {what} didn\'t say it succeeded: read its words above')
    said = (f'Rehearsal: {version} ({build}) is signed and Apple accepts it; nothing was sent' if rehearsal
            else f'{version} ({build}) is with Apple; once processed it is in TestFlight and can be chosen for the App Store')
    print(said)
    if 'GITHUB_STEP_SUMMARY' in os.environ:
        with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as summary:
            summary.write(said + '\n')


def main(arguments):
    rehearsal = '--rehearsal' in arguments
    what, *rest = [a for a in arguments if a != '--rehearsal'] or ['']
    try:
        if what == 'archive' and len(rest) == 2 and not rehearsal:
            archive(*rest)
        elif what == 'upload' and len(rest) == 3:
            upload(*rest, rehearsal)
        else:
            sys.exit(__doc__)
    except Stop as why:
        print(f'::error::{why}')
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
