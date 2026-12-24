#!/usr/bin/env python3
"""Gives GitHub what the iPhone app's release signs and uploads with. The user runs this,
in Terminal: it asks for a password, and no agent should see these files.

  scripts/release/iphone_keys.py FOLDER

FOLDER holds, and nothing else of these kinds (docs/TESTFLIGHT.md, "The keys on GitHub"):
  one .p12                  the Apple Distribution certificate with its private key
  AuthKey_<id>.p8           an App Store Connect API key, role App Manager
  three .mobileprovision    App Store Connect profiles: the app, its card, its alerts

Everything is checked first. The secrets go to the `release` environment, which opens only
to a run on `main` that the user approved. Nothing is kept here."""
import base64
import getpass
import os
import re
import subprocess
import sys
from pathlib import Path

from iphone_build import PARTS, Stop, profile_problems, read_profile
from pipeline import ENVIRONMENT, REPO


def only(folder, pattern, count=1):
    found = sorted(folder.glob(pattern))
    if len(found) != count:
        raise Stop(f'{folder} has {len(found)} {pattern} files, not {count}')
    return found


def certificate(file, password):
    """The p12's certificate (DER); the password goes by the environment, not the command."""
    def openssl(*what, given=None):
        done = subprocess.run(['/usr/bin/openssl', *what], input=given, capture_output=True,
                              env={**os.environ, 'NOON_P12': password})
        return done.stdout if done.returncode == 0 else None
    pem = openssl('pkcs12', '-in', str(file), '-clcerts', '-nokeys', '-passin', 'env:NOON_P12')
    if b'BEGIN CERTIFICATE' not in (pem or b''):
        raise Stop(f'{file.name} didn\'t open: is the password right?')
    if b'PRIVATE KEY' not in (openssl('pkcs12', '-in', str(file), '-nocerts', '-passin', 'env:NOON_P12', '-passout', 'env:NOON_P12') or b''):
        raise Stop(f'{file.name} has no private key: export the certificate from Keychain Access with its key')
    if b'Apple Distribution' not in (openssl('x509', '-noout', '-subject', given=pem) or b''):
        raise Stop(f'{file.name} is not an Apple Distribution certificate')
    if openssl('x509', '-noout', '-checkend', '86400', given=pem) is None:
        raise Stop(f'{file.name} has expired')
    return openssl('x509', '-outform', 'DER', given=pem)


def gather(folder, password, issuer):
    p12, key = only(folder, '*.p12')[0], only(folder, 'AuthKey_*.p8')[0]
    der = certificate(p12, password)
    if 'BEGIN PRIVATE KEY' not in key.read_text():
        raise Stop(f'{key.name} is not an API key')
    if not re.fullmatch(r'[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}', issuer):
        raise Stop('the issuer ID looks like 57246542-96fe-1a63-e053-0824d011072a')
    found = {'IPHONE_CERTIFICATE': base64.b64encode(p12.read_bytes()).decode(), 'IPHONE_CERTIFICATE_PASSWORD': password,
             'APPLE_API_KEY': key.read_text(), 'APPLE_API_KEY_ID': key.stem.removeprefix('AuthKey_'), 'APPLE_API_ISSUER': issuer}
    files, problems = only(folder, '*.mobileprovision', len(PARTS)), []
    read = {file: read_profile(file) for file in files}
    for _, bundle, _, secret in PARTS:
        mine = [file for file, profile in read.items()
                if profile.get('Entitlements', {}).get('application-identifier', '').partition('.')[2] == bundle]
        if len(mine) != 1:
            problems.append(f'{len(mine)} of the profiles are for {bundle}, not 1')
            continue
        problems += [f'{mine[0].name} {why}' for why in profile_problems(read[mine[0]], bundle, der)]
        found[secret] = base64.b64encode(mine[0].read_bytes()).decode()
    if problems:
        raise Stop('; '.join(problems))
    return found, key


def main():
    if len(sys.argv) != 2 or sys.argv[1].startswith('-'):
        sys.exit(__doc__)
    try:
        password = getpass.getpass('The .p12 file\'s password: ')
        issuer = input('The issuer ID (App Store Connect → Users and Access → Integrations): ').strip().lower()
        found, key = gather(Path(sys.argv[1]).expanduser(), password, issuer)
        print('The files belong together. Asking Apple whether the key works…')
        asked = subprocess.run(['xcrun', 'altool', '--list-apps', '--api-key', found['APPLE_API_KEY_ID'], '--api-issuer', issuer,
                                '--p8-file-path', str(key)], capture_output=True, text=True)
        if asked.returncode or 'dev.thenoonlight.noon' not in asked.stdout + asked.stderr:
            raise Stop('Apple didn\'t list the app for this key: ' + (asked.stderr or asked.stdout).strip()[-400:])
        for name, value in found.items():
            done = subprocess.run(['gh', 'secret', 'set', name, '-R', REPO, '--env', ENVIRONMENT], input=value,
                                  capture_output=True, text=True)
            if done.returncode:
                raise Stop(f'GitHub didn\'t take {name}: {done.stderr.strip()[-300:]}')
            print(f'  {name}')
    except Stop as why:
        print(f'iphone_keys: {why}', file=sys.stderr)
        return 1
    print('Done. Keep the .p12 and its password somewhere safe, and delete the folder.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
